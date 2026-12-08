//! The desktop's mouse-wheel settings on Linux (`Metrics.lines_per_notch` and `chars_per_notch`; see
//! `docs/design/linux-window.md`). The one source is KDE's `WheelScrollLines`, under `[KDE]` in `kdeglobals` in the user's
//! config directory (`$XDG_CONFIG_HOME`, else `$HOME/.config`) and then `$XDG_CONFIG_DIRS`. X11 has no such setting
//! (XSETTINGS has no wheel key), GNOME has none (`org.gnome.desktop.peripherals.mouse` has no scroll-lines key) and nothing
//! on Linux sets characters per notch, so those stay at the default 3.
const std = @import("std");
const x11 = @import("x11.zig");

/// Lines and characters per wheel notch, as `input.Metrics` holds them.
pub const Wheel = struct {
    lines: u32 = 3,
    chars: u32 = 3,
};

/// The largest `WheelScrollLines` taken; a larger value is taken as a malformed file and ignored.
pub const max_lines: u32 = 1000;

/// The `WheelScrollLines` of the `[KDE]` group of a `kdeglobals` file's text: null when the key is absent, not a plain
/// decimal number, or above `max_lines`. The last assignment in the group wins.
pub fn parseKdeglobals(text: []const u8) ?u32 {
    var in_group = false;
    var found: ?u32 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
        if (line[0] == '[') {
            in_group = std.mem.eql(u8, line, "[KDE]");
            continue;
        }
        if (!in_group) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), "WheelScrollLines")) continue;
        const v = std.mem.trim(u8, line[eq + 1 ..], " \t");
        const n = std.fmt.parseInt(u32, v, 10) catch {
            found = null;
            continue;
        };
        found = if (n <= max_lines) n else null;
    }
    return found;
}

/// The wheel settings from the first of `dirs` whose `kdeglobals` has a valid `WheelScrollLines`; the default where none does.
pub fn readDirs(alloc: std.mem.Allocator, dirs: []const []const u8) Wheel {
    var w: Wheel = .{};
    for (dirs) |dir| {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/kdeglobals", .{dir}) catch continue;
        const text = (x11.readFile(alloc, path) catch continue) orelse continue;
        defer alloc.free(text);
        if (parseKdeglobals(text)) |n| {
            w.lines = n;
            return w;
        }
    }
    return w;
}

/// `readDirs` over the process's config directories: `$XDG_CONFIG_HOME` (else `$HOME/.config`), then `$XDG_CONFIG_DIRS` (else
/// `/etc/xdg`).
pub fn read(alloc: std.mem.Allocator) Wheel {
    var dirs: [10][]const u8 = undefined;
    var n: usize = 0;
    var home_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (env("XDG_CONFIG_HOME")) |d| {
        dirs[n] = d;
        n += 1;
    } else if (env("HOME")) |h| {
        if (std.fmt.bufPrint(&home_buf, "{s}/.config", .{h})) |d| {
            dirs[n] = d;
            n += 1;
        } else |_| {}
    }
    var it = std.mem.splitScalar(u8, env("XDG_CONFIG_DIRS") orelse "/etc/xdg", ':');
    while (it.next()) |d| {
        if (d.len == 0 or n == dirs.len) continue;
        dirs[n] = d;
        n += 1;
    }
    return readDirs(alloc, dirs[0..n]);
}

fn env(name: [*:0]const u8) ?[]const u8 {
    const v = std.mem.span(std.c.getenv(name) orelse return null);
    return if (v.len == 0) null else v;
}
