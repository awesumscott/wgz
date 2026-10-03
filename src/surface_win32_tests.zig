//! Windows-only tests: a hidden parent window with a child surface, no user interaction.
const std = @import("std");
const gpu = @import("gpu.zig");
const win32 = @import("surface_win32.zig");

test "hidden parent + child: window metrics and surface configure/acquire/present" {
    const alloc = std.testing.allocator;
    const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz test"), 320, 200, false);
    defer host.destroy();
    const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 320, .height = 200 });
    defer child.destroy();
    host.attach(child);

    var m = child.metrics();
    try std.testing.expectEqual(@as(u32, 320), m.width);
    try std.testing.expectEqual(@as(u32, 200), m.height);
    try std.testing.expect(m.dpi >= 96);

    // WM_SIZE reaches the child and is published to the queue.
    host.resizeClient(400, 240);
    _ = host.pump();
    m = child.metrics();
    try std.testing.expectEqual(@as(u32, 400), m.width);
    try std.testing.expectEqual(@as(u32, 240), m.height);
    var saw_metrics = false;
    while (child.input.pop()) |ev| switch (ev) {
        .metrics => |mm| if (mm.width == 400 and mm.height == 240) {
            saw_metrics = true;
        },
        else => {},
    };
    try std.testing.expect(saw_metrics);

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try child.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = .d3d12 });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();
    const queue = device.queue();
    defer queue.deinit();

    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;
    try std.testing.expect(surf.supportsPresentMode(adapter, .fifo));
    surf.configure(.{ .device = device, .format = fmt, .width = m.width, .height = m.height });

    const frame = surf.acquire();
    defer frame.deinit();
    try std.testing.expect(frame.status == .ok or frame.status == .suboptimal);
    const tex = frame.texture.?;
    try std.testing.expectEqual(@as(u32, 400), tex.width());
    try std.testing.expectEqual(@as(u32, 240), tex.height());
    const view = try tex.createView(.{});
    defer view.deinit();
    const enc = try device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(view, .{ .r = 0.1, .g = 0.4, .b = 0.8, .a = 1 })} });
    pass.end();
    pass.deinit();
    const cb = try enc.finish();
    defer cb.deinit();
    queue.submit(&.{cb});
    surf.present();
}
