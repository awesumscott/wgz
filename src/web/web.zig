//! Browser host for wgz (wasm32-freestanding). Pairs with `web/wgz.js`.
//!
//! Division of labour: JS owns everything asynchronous or DOM-bound (adapter/device acquisition,
//! the canvas, `requestAnimationFrame`, pointer listeners, resize observation). Before any Zig
//! runs, JS has the adapter, device and canvas surface ready and registers them in its handle
//! table. It then calls the exported `wgz_web_start`; from there the app drives frames through
//! the exported `wgz_web_frame`, and drains input with `nextEvent`.
//!
//! An app root file declares `pub fn init(host: web.Host) !void` and `pub fn frame(time_ms: f64) void`
//! and calls `web.exportApp(@This())` in a comptime block. It should also set
//! `pub const std_options = web.std_options;` and `pub const panic = web.panic;` so that logging
//! and panics reach the browser console.
const std = @import("std");
const gpu = @import("../gpu.zig");
const input = @import("wgz_input");
const c = gpu.c;

extern "env" fn wgz_web_log(level: u32, ptr: [*]const u8, len: usize) void;
extern "env" fn wgz_web_wake() void;
extern "env" fn wgz_web_set_text_input(enabled: u32, x: f32, y: f32, w: f32, h: f32) void;
extern "env" fn wgz_web_cancel_composition() void;

// ---------------------------------------------------------------- logging

/// Writes one line to the browser console (0 = error, 1 = warn, 2 = info, 3 = debug).
pub fn logLine(level: u32, msg: []const u8) void {
    wgz_web_log(level, msg.ptr, msg.len);
}

/// Formatted console logging (truncates at 2 KiB).
pub fn log(level: u32, comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch &buf;
    logLine(level, s);
}

fn stdLog(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    const lvl: u32 = switch (level) {
        .err => 0,
        .warn => 1,
        .info => 2,
        .debug => 3,
    };
    if (scope == .default) log(lvl, fmt, args) else log(lvl, "(" ++ @tagName(scope) ++ ") " ++ fmt, args);
}

/// Routes `std.log` to the console. Use as `pub const std_options = web.std_options;`.
pub const std_options: std.Options = .{ .logFn = stdLog };

fn panicFn(msg: []const u8, _: ?usize) noreturn {
    @branchHint(.cold);
    log(0, "panic: {s}", .{msg});
    @trap();
}

/// Logs the message then traps. Use as `pub const panic = web.panic;`.
pub const panic = std.debug.FullPanic(panicFn);

// ---------------------------------------------------------------- memory for the shim

const alloc_header = 16;

/// Allocates scratch memory for the JS shim (strings, callback arguments, mapped-range staging).
/// Returns 0 on failure. The block is 16-byte aligned.
export fn wgz_alloc(len: usize) usize {
    const a = std.heap.wasm_allocator;
    const mem = a.alignedAlloc(u8, .@"16", len + alloc_header) catch return 0;
    std.mem.writeInt(usize, mem[0..@sizeOf(usize)], len + alloc_header, .little);
    return @intFromPtr(mem.ptr) + alloc_header;
}

/// Frees a block from `wgz_alloc`.
export fn wgz_free(ptr: usize) void {
    if (ptr == 0) return;
    const base: [*]align(16) u8 = @ptrFromInt(ptr - alloc_header);
    const total = std.mem.readInt(usize, base[0..@sizeOf(usize)], .little);
    std.heap.wasm_allocator.free(base[0..total]);
}

// ---------------------------------------------------------------- layout table

const layout_structs = [_][]const u8{
    "WGPUStringView",                       "WGPUChainedStruct",             "WGPUBufferMapCallbackInfo",
    "WGPURequestAdapterCallbackInfo",       "WGPURequestDeviceCallbackInfo", "WGPUUncapturedErrorCallbackInfo",
    "WGPUAdapterInfo",                      "WGPUBlendComponent",            "WGPUBufferBindingLayout",
    "WGPUBufferDescriptor",                 "WGPUColor",                     "WGPUCommandEncoderDescriptor",
    "WGPUConstantEntry",                    "WGPUExtent3D",                  "WGPUMultisampleState",
    "WGPUOrigin3D",                         "WGPUPipelineLayoutDescriptor",  "WGPUPrimitiveState",
    "WGPURenderPassDepthStencilAttachment", "WGPUSamplerBindingLayout",      "WGPUSamplerDescriptor",
    "WGPUShaderModuleDescriptor",           "WGPUShaderSourceWGSL",          "WGPUStencilFaceState",
    "WGPUStorageTextureBindingLayout",      "WGPUSurfaceCapabilities",       "WGPUSurfaceConfiguration",
    "WGPUSurfaceTexture",                   "WGPUTexelCopyBufferLayout",     "WGPUTextureBindingLayout",
    "WGPUVertexAttribute",                  "WGPUBindGroupEntry",            "WGPUBindGroupLayoutEntry",
    "WGPUBlendState",                       "WGPUComputePassDescriptor",     "WGPUComputeState",
    "WGPUDepthStencilState",                "WGPULimits",                    "WGPURenderPassColorAttachment",
    "WGPURequestAdapterOptions",            "WGPUTexelCopyBufferInfo",       "WGPUTexelCopyTextureInfo",
    "WGPUTextureDescriptor",                "WGPUVertexBufferLayout",        "WGPUBindGroupDescriptor",
    "WGPUBindGroupLayoutDescriptor",        "WGPUColorTargetState",          "WGPUComputePipelineDescriptor",
    "WGPUDeviceDescriptor",                 "WGPURenderPassDescriptor",      "WGPUTextureViewDescriptor",
    "WGPUVertexState",                      "WGPUFragmentState",             "WGPURenderPipelineDescriptor",
    "WGPUQuerySetDescriptor",               "WGPUPassTimestampWrites",
};

/// One line per struct: `Name:size:field=offset/size,...` (without the `WGPU` prefix). The shim
/// parses it at startup, so struct layouts always come from the translated header rather than
/// from hand-copied numbers.
const layout_text = blk: {
    @setEvalBranchQuota(200_000);
    var s: []const u8 = "";
    for (layout_structs) |name| {
        const T = @field(c, name);
        s = s ++ name["WGPU".len..] ++ std.fmt.comptimePrint(":{d}:", .{@sizeOf(T)});
        const info = @typeInfo(T).@"struct";
        for (info.field_names, info.field_types, 0..) |fname, F, i| {
            s = s ++ fname ++ std.fmt.comptimePrint("={d}/{d}", .{ @offsetOf(T, fname), @sizeOf(F) });
            if (i + 1 < info.field_names.len) s = s ++ ",";
        }
        s = s ++ "\n";
    }
    break :blk s;
};

/// Pointer to the struct layout table (see `layout_text`).
export fn wgz_layout_ptr() [*]const u8 {
    return layout_text.ptr;
}

/// Length of the struct layout table.
export fn wgz_layout_len() usize {
    return layout_text.len;
}

// ---------------------------------------------------------------- input / events

const queue_capacity = 1024;
comptime {
    if (queue_capacity < input.transitions_per_contact * input.max_contacts) @compileError("the web queue must hold every transition of max_contacts contacts");
}
var queue: input.EventQueue(queue_capacity) = .{};

fn push(e: input.InputEvent) void {
    _ = queue.push(e);
}

/// Pops the oldest pending event, or null when the queue is empty. Call until null each frame. The same `input.InputEvent`
/// the native backend delivers: pointer and wheel (phase `.wheel`) in physical canvas pixels, `metrics` for a canvas resize
/// (CSS size or devicePixelRatio changed), `key`, `text`, `focus` and, with `start({ preedit: true })`, `preedit`. Pointers also report `.enter`/`.leave` for every kind (DOM
/// pointerenter/pointerleave, as WM_POINTERENTER/LEAVE); the pointer is captured on down, so a drag released off the canvas gets
/// its `.leave` after the `.up`, as do touch and pen. When the app does not drain, the queue (1024) coalesces
/// superseded pointer moves before it loses anything; see `input_queue.zig`.
pub fn nextEvent() ?input.InputEvent {
    return queue.pop();
}

/// Number of events lost because the app did not drain the queue (capacity 1024) even after coalescing: evicted moves and
/// rejected events. Superseded moves that coalescing merged are not counted.
pub fn droppedEvents() usize {
    return @intCast(queue.dropped());
}

/// Number of lost events that were state changes (pointer down/up/cancel/enter/leave, key, text, focus, metrics); nonzero means a
/// contact or key may be stuck.
pub fn lostTransitions() usize {
    return @intCast(queue.lostTransitions());
}

export fn wgz_web_pointer(phase: u32, pointer_id: i32, pointer_type: u32, x: f64, y: f64, button: i32, buttons: u32, pressure: f32, time_ms: f64) void {
    push(.{ .pointer = input.pointerEventFromWeb(phase, pointer_id, pointer_type, x, y, button, buttons, pressure, time_ms) });
}

export fn wgz_web_wheel(x: f64, y: f64, dx: f64, dy: f64, buttons: u32, time_ms: f64, unit: u32) void {
    push(.{ .pointer = input.wheelEventFromWeb(x, y, dx, dy, buttons, time_ms, unit) });
}

export fn wgz_web_resize(width: u32, height: u32, dpr: f64) void {
    push(.{ .metrics = input.metricsFromWeb(width, height, dpr) });
}

var held: input.HeldKeys = .{};
var last_key: input.KeyEvent = .{ .key = .unidentified, .phase = .up };

export fn wgz_web_key(ordinal: u32, down: u32, repeat: u32, mods: u32, time_ms: f64, char: u32) void {
    const ev = input.keyEventFromWeb(ordinal, down != 0, repeat != 0, mods, time_ms, char);
    held.track(ev);
    last_key = ev;
    push(.{ .key = ev });
}

export fn wgz_web_text(codepoint: u32) void {
    if (input.isTextCodepoint(codepoint)) push(.{ .text = @intCast(codepoint) });
}

export fn wgz_web_focus(focused: u32) void {
    // Keys held while focus leaves would never see their keyup: release them first, with the latest known modifiers and time.
    if (focused == 0) while (held.drain()) |k| push(.{ .key = .{ .key = k, .phase = .up, .mods = last_key.mods, .time_ms = last_key.time_ms } });
    push(.{ .focus = focused != 0 });
}

/// The composition in progress, whole, as UTF-8 at `ptr[0..len]` with a byte cursor range (both `0xFFFFFFFF` for none). The
/// shim calls it only when the page started with `preedit: true`; an empty text clears.
export fn wgz_web_preedit(ptr: [*]const u8, len: usize, cursor_start: u32, cursor_end: u32) void {
    push(.{ .preedit = input.preeditFromWeb(ptr[0..len], cursor_start, cursor_end) });
}

/// Turns text input on or off. While on, committed text (typing, paste, IME results) arrives as `InputEvent.text` (the composition before it as `InputEvent.preedit` when the page opted in),
/// through a hidden `<textarea>` the shim places at `caret` (physical canvas pixels) so the browser's IME popup
/// appears there; call it again when the caret moves. Turning it on moves keyboard focus to that textarea (key
/// events keep flowing), turning it off hands focus back to the canvas. A no-op unless the page started the shim with
/// `keyboard: true`.
pub fn setTextInput(enabled: bool, caret: input.Rect) void {
    wgz_web_set_text_input(@intFromBool(enabled), caret.x, caret.y, caret.width, caret.height);
}

/// Ends the IME composition in progress without committing it, for a consumer whose own focus moves to another field, where
/// the text would be wrong: the shim empties its textarea and swallows what the browser still delivers for that composition,
/// and a `preedit` showing (with `start({ preedit: true })`) is cleared with one empty one. Text input stays on and the
/// textarea keeps the focus, so typing goes on. Nothing with text input off, or unless the page started the shim with
/// `keyboard: true`.
pub fn cancelComposition() void {
    wgz_web_cancel_composition();
}

// ---------------------------------------------------------------- canvas surface

fn NonNull(comptime T: type) type {
    return @typeInfo(T).optional.child;
}

/// A `<canvas>` WebGPU context. Presentation is implicit: the texture from `currentTexture` is
/// shown when the frame's JS task ends, so there is nothing to present.
pub const CanvasSurface = struct {
    handle: NonNull(c.WGPUSurface),

    /// Configures (or reconfigures) the surface at `width` x `height` physical pixels. The shim
    /// resizes the canvas backing store to match.
    pub fn configure(self: CanvasSurface, device: gpu.Device, format: gpu.TextureFormat, width: u32, height: u32) void {
        self.configureWithUsage(device, format, width, height, .{ .render_attachment = true });
    }

    /// `configure` with explicit texture usage (add `copy_dst` to copy a frame rendered elsewhere into the canvas).
    pub fn configureWithUsage(self: CanvasSurface, device: gpu.Device, format: gpu.TextureFormat, width: u32, height: u32, usage: gpu.TextureUsage) void {
        const cfg: c.WGPUSurfaceConfiguration = .{
            .device = device.handle,
            .format = @backingInt(format),
            .usage = @bitCast(usage),
            .width = width,
            .height = height,
            .alphaMode = c.WGPUCompositeAlphaMode_Opaque,
            .presentMode = c.WGPUPresentMode_Fifo,
        };
        c.wgpuSurfaceConfigure(self.handle, &cfg);
    }

    /// The browser's preferred canvas format (`navigator.gpu.getPreferredCanvasFormat()`).
    pub fn preferredFormat(self: CanvasSurface, adapter: gpu.Adapter) gpu.TextureFormat {
        var caps: c.WGPUSurfaceCapabilities = .{};
        _ = c.wgpuSurfaceGetCapabilities(self.handle, adapter.handle, &caps);
        defer c.wgpuSurfaceCapabilitiesFreeMembers(caps);
        return if (caps.formatCount > 0) @fromBackingInt(caps.formats[0]) else .bgra8_unorm;
    }

    /// This frame's texture, or null when the canvas has no drawable size. Valid for the current
    /// frame only; release it with `Texture.deinit`.
    pub fn currentTexture(self: CanvasSurface) ?gpu.Texture {
        var st: c.WGPUSurfaceTexture = .{};
        c.wgpuSurfaceGetCurrentTexture(self.handle, &st);
        if (st.status != c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal and
            st.status != c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal) return null;
        return .{ .handle = st.texture orelse return null };
    }

    /// No-op on the web (the canvas presents implicitly); kept so frame code matches native.
    pub fn present(self: CanvasSurface) void {
        _ = c.wgpuSurfacePresent(self.handle);
    }

    /// Drops this reference.
    pub fn deinit(self: CanvasSurface) void {
        c.wgpuSurfaceRelease(self.handle);
    }
};

/// What the page hands the app at startup.
pub const Host = struct {
    adapter: gpu.Adapter,
    device: gpu.Device,
    surface: CanvasSurface,
    /// Initial canvas size in physical pixels and devicePixelRatio, the same shape as later `metrics` events.
    metrics: input.Metrics,
};

/// The idle-gating answer a frame can return (see `exportApp`); the same type as `frame_loop.TickResult`.
pub const TickResult = @import("../tick.zig").TickResult;

/// Asks the page to schedule a frame if none is pending. Call it when the app has work that arrived outside the page's own
/// events (a fetch or decode finished, a timer fired). Cheap and safe to call repeatedly: any number of wakes before the
/// next frame schedule one, and a wake during a frame that answers `.idle` still schedules another. From JS, use the `wake()`
/// that `start` returns.
pub fn wake() void {
    wgz_web_wake();
}

/// Exports `wgz_web_start` and `wgz_web_frame` for `App`, which must declare `pub fn init(host: Host) !void` and a frame:
/// `pub fn frame(time_ms: f64) void` renders on every `requestAnimationFrame`; `pub fn frame(time_ms: f64) TickResult` is
/// idle-gated: `.render` draws now, `.idle` stops scheduling frames until a wake, `.poll` keeps scheduling without drawing.
/// Wake sources are any queued input event (pointer, wheel, key, text, focus), a canvas resize or devicePixelRatio change,
/// and `wake()`. `time_ms` is the rAF timestamp, so after an idle spell it jumps far past the previous frame's: clamp dt before
/// animating. `wgz_web_frame` returns the answer as a `u32` (`TickResult.toWord`); a `void` frame returns 0, "keep going".
pub fn exportApp(comptime App: type) void {
    const result = @typeInfo(@TypeOf(App.frame)).@"fn".return_type.?;
    comptime if (result != void and result != TickResult) @compileError("App.frame must return void or web.TickResult");
    const S = struct {
        fn start(adapter: u32, device: u32, surface: u32, width: u32, height: u32, dpr: f64) callconv(.c) u32 {
            const host: Host = .{
                .adapter = .{ .handle = @ptrFromInt(adapter) },
                .device = .{ .handle = @ptrFromInt(device) },
                .surface = .{ .handle = @ptrFromInt(surface) },
                .metrics = input.metricsFromWeb(width, height, dpr),
            };
            App.init(host) catch |err| {
                log(0, "init failed: {s}", .{@errorName(err)});
                return 0;
            };
            return 1;
        }
        fn frame(time_ms: f64) callconv(.c) u32 {
            if (result == void) {
                App.frame(time_ms);
                return TickResult.render.toWord();
            }
            return App.frame(time_ms).toWord();
        }
    };
    @export(&S.start, .{ .name = "wgz_web_start" });
    @export(&S.frame, .{ .name = "wgz_web_frame" });
}
