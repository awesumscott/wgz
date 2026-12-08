//! On-device tests of the embedded shape, `android.ChildSurface` (`test-android`): windows come from `AImageReader`s (the media
//! NDK, opened at run time), which a headless exe can make without an activity, and what the frame loop presents to them is read
//! back as images. The lifecycle machine's own tests cover every callback order on the host (`android/lifecycle.zig`); these
//! drive the real surface through the entry a managed host calls.
const std = @import("std");
const gpu = @import("gpu.zig");
const android = @import("android.zig");
const input = @import("wgz_input");
const sync = input.sync;
const frame_loop = @import("frame_loop.zig");
const Headless = @import("headless.zig");
const T = std.testing;

/// The media NDK's image reader calls (`<media/NdkImageReader.h>`), looked up in `libmediandk.so`.
const Media = struct {
    new: *const fn (w: i32, h: i32, format: i32, usage: u64, max_images: i32, out: *?*anyopaque) callconv(.c) i32,
    get_window: *const fn (reader: *anyopaque, out: *?*anyopaque) callconv(.c) i32,
    acquire_latest: *const fn (reader: *anyopaque, out: *?*anyopaque) callconv(.c) i32,
    plane_data: *const fn (image: *anyopaque, plane: i32, data: *?[*]u8, len: *i32) callconv(.c) i32,
    image_delete: *const fn (image: *anyopaque) callconv(.c) void,
    reader_delete: *const fn (reader: *anyopaque) callconv(.c) void,

    fn open() !Media {
        const lib = std.c.dlopen("libmediandk.so", .{ .NOW = true }) orelse return error.NoMediaNdk;
        return .{
            .new = @ptrCast(@alignCast(std.c.dlsym(lib, "AImageReader_newWithUsage") orelse return error.NoMediaNdk)),
            .get_window = @ptrCast(@alignCast(std.c.dlsym(lib, "AImageReader_getWindow") orelse return error.NoMediaNdk)),
            .acquire_latest = @ptrCast(@alignCast(std.c.dlsym(lib, "AImageReader_acquireLatestImage") orelse return error.NoMediaNdk)),
            .plane_data = @ptrCast(@alignCast(std.c.dlsym(lib, "AImage_getPlaneData") orelse return error.NoMediaNdk)),
            .image_delete = @ptrCast(@alignCast(std.c.dlsym(lib, "AImage_delete") orelse return error.NoMediaNdk)),
            .reader_delete = @ptrCast(@alignCast(std.c.dlsym(lib, "AImageReader_delete") orelse return error.NoMediaNdk)),
        };
    }
};

/// A window that is an image reader's input: what is presented to it arrives as images.
const Reader = struct {
    media: Media,
    reader: *anyopaque,
    window: *anyopaque,

    const rgba8888 = 1; // AIMAGE_FORMAT_RGBA_8888
    const usage = 3 | 0x200; // AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN | GPU_COLOR_OUTPUT

    fn open(media: Media, w: i32, h: i32) !Reader {
        var reader: ?*anyopaque = null;
        if (media.new(w, h, rgba8888, usage, 4, &reader) != 0) return error.NoImageReader;
        errdefer media.reader_delete(reader.?);
        var window: ?*anyopaque = null;
        if (media.get_window(reader.?, &window) != 0) return error.NoImageReader;
        return .{ .media = media, .reader = reader.?, .window = window.? };
    }

    fn close(self: Reader) void {
        self.media.reader_delete(self.reader);
    }

    /// The first texel of the newest image presented since the last call, null when none was; older images are dropped.
    fn latest(self: Reader) ?[4]u8 {
        var image: ?*anyopaque = null;
        if (self.media.acquire_latest(self.reader, &image) != 0) return null;
        defer self.media.image_delete(image.?);
        var data: ?[*]u8 = null;
        var len: i32 = 0;
        if (self.media.plane_data(image.?, 0, &data, &len) != 0 or len < 4) return .{ 0, 0, 0, 0 };
        return data.?[0..4].*;
    }

    /// Waits for an image presented from now on and answers its first texel; null when none came in two seconds.
    fn next(self: Reader) ?[4]u8 {
        _ = self.latest();
        const t0 = sync.nowNs();
        while (sync.nowNs() - t0 < 2_000_000_000) {
            if (self.latest()) |px| return px;
            sync.sleepMs(5);
        }
        return null;
    }

    /// Waits for an image, one presented already included, and answers its first texel; null when none came in two seconds.
    fn any(self: Reader) ?[4]u8 {
        const t0 = sync.nowNs();
        while (sync.nowNs() - t0 < 2_000_000_000) {
            if (self.latest()) |px| return px;
            sync.sleepMs(5);
        }
        return null;
    }

    /// Whether no image is presented for a quarter of a second.
    fn quiet(self: Reader) bool {
        _ = self.latest();
        sync.sleepMs(250);
        return self.latest() == null;
    }
};

fn clearFrame(_: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
    const enc = try f.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(f.view, .{ .r = 1, .g = 0, .b = 0, .a = 1 })} });
    pass.end();
    pass.deinit();
    const cb = try enc.finish();
    defer cb.deinit();
    f.queue.submit(&.{cb});
}

/// The newest `metrics` event in `q`, draining it.
fn lastMetrics(q: *input.InputQueue) ?input.Metrics {
    var m: ?input.Metrics = null;
    while (q.pop()) |ev| switch (ev) {
        .metrics => |x| m = x,
        else => {},
    };
    return m;
}

test "ChildSurface: the loop renders into each window the host gives while attached, and nothing renders into one destroyed" {
    const media = Media.open() catch return error.SkipZigTest;
    const a = try Reader.open(media, 64, 48);
    defer a.close();
    const b = try Reader.open(media, 80, 40);
    defer b.close();

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    var loop: frame_loop.FrameLoop = .{};
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();

    var events: input.InputQueue = .{};
    var child: android.ChildSurface = .init(.{ .scale = 2.625, .input = &events });
    errdefer child.deinit();

    // A window before the loop: its metrics, nothing rendering.
    child.windowCreated(a.window);
    try T.expectEqual(input.Metrics{ .width = 64, .height = 48, .scale = 2.625 }, lastMetrics(&events).?);
    try T.expectEqual(@as(?gpu.TextureFormat, null), child.format());

    child.attachLoop(&loop, .{ .instance = instance, .adapter = adapter, .device = device, .on_frame = clearFrame });
    try T.expect(loop.isRunning());
    try T.expect(child.format() != null);
    const red = a.next() orelse return error.NoFrame;
    try T.expectEqual(@as(u8, 255), red[0]);
    try T.expectEqual(@as(u8, 0), red[1]);

    // The scale changes: new metrics, the same window.
    child.setScale(3);
    try T.expectEqual(input.Metrics{ .width = 64, .height = 48, .scale = 3 }, lastMetrics(&events).?);

    // A second window before the first is destroyed takes over at once; the first's late destruction changes nothing.
    child.windowCreated(b.window);
    try T.expectEqual(@as(u32, 80), lastMetrics(&events).?.width);
    _ = b.next() orelse return error.NoFrame;
    try T.expect(a.quiet());
    child.windowDestroyed(a.window);
    try T.expect(loop.isRunning());
    _ = b.next() orelse return error.NoFrame;

    // The window goes: when the call returns nothing renders, and the metrics are 0 x 0.
    child.windowDestroyed(b.window);
    try T.expect(!loop.isRunning());
    try T.expectEqual(@as(u32, 0), lastMetrics(&events).?.width);
    try T.expect(b.quiet());

    // A new window renders again with the same loop and device; a resize of it publishes its size.
    child.windowCreated(a.window);
    try T.expect(loop.isRunning());
    _ = a.next() orelse return error.NoFrame;
    child.windowChanged(a.window);
    try T.expectEqual(@as(u32, 64), lastMetrics(&events).?.width);

    // Detached, nothing renders and there is no format; attached again, it does.
    child.detachLoop();
    try T.expect(!loop.isRunning());
    try T.expectEqual(@as(?gpu.TextureFormat, null), child.format());
    try T.expect(a.quiet());
    child.attachLoop(&loop, .{ .instance = instance, .adapter = adapter, .device = device, .on_frame = clearFrame });
    _ = a.next() orelse return error.NoFrame;

    // `deinit` with the loop attached stops it and drops the surface.
    child.deinit();
    try T.expect(!loop.isRunning());
    try T.expect(a.quiet());
}

fn greenFrame(_: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
    const enc = try f.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(f.view, .{ .r = 0, .g = 1, .b = 0, .a = 1 })} });
    pass.end();
    pass.deinit();
    const cb = try enc.finish();
    defer cb.deinit();
    f.queue.submit(&.{cb});
}

fn idle(_: ?*anyopaque, _: *frame_loop.Tick) anyerror!frame_loop.TickResult {
    return .idle;
}

test "ChildSurface: a redraw the host asks for owes a frame of a loop that is idle" {
    const media = Media.open() catch return error.SkipZigTest;
    const a = try Reader.open(media, 64, 48);
    defer a.close();

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();

    var child: android.ChildSurface = .init(.{});
    defer child.deinit();
    child.windowCreated(a.window);
    var loop: frame_loop.FrameLoop = .{};
    child.attachLoop(&loop, .{ .instance = instance, .adapter = adapter, .device = device, .on_frame = clearFrame, .on_tick = idle, .idle_ms = 10_000 });
    _ = a.any() orelse return error.NoFrame; // the frame a new surface owes
    try T.expect(a.quiet()); // then idle
    child.windowRedrawNeeded(a.window);
    _ = a.any() orelse return error.NoFrame;
    try T.expect(a.quiet());
}

test "ChildSurface: attaching another loop without a detach stops the first and renders through the second" {
    const media = Media.open() catch return error.SkipZigTest;
    const a = try Reader.open(media, 64, 48);
    defer a.close();

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();

    var child: android.ChildSurface = .init(.{});
    defer child.deinit();
    child.windowCreated(a.window);
    var first: frame_loop.FrameLoop = .{};
    child.attachLoop(&first, .{ .instance = instance, .adapter = adapter, .device = device, .on_frame = clearFrame });
    try T.expectEqual(@as(u8, 255), (a.next() orelse return error.NoFrame)[0]);

    var second: frame_loop.FrameLoop = .{};
    child.attachLoop(&second, .{ .instance = instance, .adapter = adapter, .device = device, .on_frame = greenFrame });
    try T.expect(!first.isRunning());
    try T.expect(second.isRunning());
    _ = a.next() orelse return error.NoFrame; // a frame the first may have queued before it stopped
    const px = a.next() orelse return error.NoFrame;
    try T.expectEqual(@as(u8, 0), px[0]);
    try T.expectEqual(@as(u8, 255), px[1]);

    // The window goes: the loop rendering into it is the one stopped.
    child.windowDestroyed(a.window);
    try T.expect(!second.isRunning());
    try T.expect(a.quiet());
}

test "ChildSurface: a loop detached or deinit-ed can be freed while the host's queue is still fed" {
    const media = Media.open() catch return error.SkipZigTest;
    const a = try Reader.open(media, 64, 48);
    defer a.close();

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();

    var events: input.InputQueue = .{};
    var child: android.ChildSurface = .init(.{ .input = &events });
    defer child.deinit();
    child.windowCreated(a.window);

    // Detached: the queue no longer wakes the loop, which the app may then free while the host goes on pushing.
    const first = try T.allocator.create(frame_loop.FrameLoop);
    first.* = .{};
    child.attachLoop(first, .{ .instance = instance, .adapter = adapter, .device = device, .on_frame = clearFrame });
    _ = a.next() orelse return error.NoFrame;
    child.detachLoop();
    try T.expectEqual(@as(?*sync.Waker, null), events.waker.load(.acquire));
    T.allocator.destroy(first);
    child.setScale(2); // wgz's own `metrics` push
    try T.expect(events.push(.{ .focus = true })); // and the host's

    // The same after `deinit` with the loop attached.
    const second = try T.allocator.create(frame_loop.FrameLoop);
    second.* = .{};
    child.attachLoop(second, .{ .instance = instance, .adapter = adapter, .device = device, .on_frame = clearFrame });
    _ = a.next() orelse return error.NoFrame;
    child.deinit();
    try T.expectEqual(@as(?*sync.Waker, null), events.waker.load(.acquire));
    T.allocator.destroy(second);
    try T.expect(events.push(.{ .focus = false }));
}
