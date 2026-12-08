//! `android_test`: runs a headless test exe on an Android device or emulator over `adb` (the `test-android` step, docs/design/android.md,
//! "Tests"). No APK: the exe is pushed to `/data/local/tmp` and run with `adb shell`. With `--apk` it installs and starts an APK
//! instead and waits for a line in logcat (`test-android-apk`).
//!
//! usage: android_test [--platform-tools <dir>] (--exe <abi> <path>)...
//!        android_test [--platform-tools <dir>] --apk <path> <package> <log tag> <text> (--dex <path> yes|no)...
//!        android_test [--platform-tools <dir>] --window <path> <package> <log tag> [--ime <path>]
//!
//! `adb` is `<dir>/adb` (or `adb.exe`) when `--platform-tools` is given; otherwise the pinned default directory when it holds one,
//! else the first on `PATH`. The device is `ANDROID_SERIAL` when set, else the only one attached. The exe run is the first of the
//! device's ABIs (`ro.product.cpu.abilist`, in its order) that one was given for. Prints the lines of the run that are not a passing
//! test, then `<model> (<abi>, API <n>): <p> passed, <s> skipped, <f> failed`; `WGZ_VK_FORCE_1_1=1` on the host is passed on to
//! the exe (the port's Vulkan 1.1 path on any device). Exits non-zero when anything failed, the exe
//! died, or no `adb`, device or matching ABI was found, naming which. An APK is installed (`-r -t`), its `NativeActivity` started,
//! and logcat read for up to `log_wait_ms` until a line under `<log tag>` holds `<text>`; then the app is stopped. `--window`
//! drives the window demo (`src/demo_android.zig`) through HOME and back, `wm size`, a rotation, pointer and key input, and with
//! `--ime` text input through the test IME (`runWindow`). `--dex` first checks that an APK does, or does not, hold a dex.
const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;

/// Where the exe goes on the device: writable by `adb shell` and executable.
const remote_dir = "/data/local/tmp/wgz-test";

/// An Android ABI a test exe is built for.
pub const Abi = enum {
    x86_64,
    arm64,

    /// The ABI's name in `ro.product.cpu.abilist`.
    pub fn androidName(a: Abi) []const u8 {
        return switch (a) {
            .x86_64 => "x86_64",
            .arm64 => "arm64-v8a",
        };
    }
};

/// The counts a run of the test exe ends with.
pub const Summary = struct {
    passed: usize,
    skipped: usize,
    failed: usize,
};

/// The counts from the last summary line in `out`, the output of a test exe built with Zig's runner (`All N tests passed.`,
/// `P passed; S skipped; F failed.`) or the port's (`port: P passed, F failed, S tests skipped, ... (X more skipped themselves)`,
/// where both kinds of skip are counted as skipped); null when it has none (the exe died first).
pub fn parseSummary(out: []const u8) ?Summary {
    var found: ?Summary = null;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (summaryLine(line)) |s| found = s;
    }
    return found;
}

fn summaryLine(line: []const u8) ?Summary {
    var n: [4]usize = undefined;
    if (scan(line, &.{ "All ", " tests passed." }, n[0..1])) return .{ .passed = n[0], .skipped = 0, .failed = 0 };
    if (scan(line, &.{ "", " passed; ", " skipped; ", " failed." }, n[0..3])) return .{ .passed = n[0], .skipped = n[1], .failed = n[2] };
    if (scan(line, &.{ "port: ", " passed, ", " failed, ", " tests skipped, see src/port/skips.zig (", " more skipped themselves)" }, n[0..4])) {
        return .{ .passed = n[0], .failed = n[1], .skipped = n[2] + n[3] };
    }
    return null;
}

/// Whether `line` is `parts[0]`, a decimal, `parts[1]`, a decimal, ... `parts[parts.len - 1]` exactly; the numbers go to `nums`.
fn scan(line: []const u8, parts: []const []const u8, nums: []usize) bool {
    std.debug.assert(parts.len == nums.len + 1);
    var rest = line;
    for (parts, 0..) |p, i| {
        if (!std.mem.startsWith(u8, rest, p)) return false;
        rest = rest[p.len..];
        if (i == nums.len) return rest.len == 0;
        const digits = for (rest, 0..) |ch, k| {
            if (!std.ascii.isDigit(ch)) break k;
        } else rest.len;
        if (digits == 0) return false;
        nums[i] = std.fmt.parseInt(usize, rest[0..digits], 10) catch return false;
        rest = rest[digits..];
    }
    unreachable;
}

/// Whether `line` reports a passing test (`i/n name...OK`), which the step leaves out of what it prints.
pub fn isPassLine(line: []const u8) bool {
    const l = std.mem.trimEnd(u8, line, "\r");
    if (!std.mem.endsWith(u8, l, "...OK")) return false;
    const slash = std.mem.indexOfScalar(u8, l, '/') orelse return false;
    for (l[0..slash]) |ch| if (!std.ascii.isDigit(ch)) return false;
    return slash != 0;
}

/// One line of `adb devices`.
pub const Device = struct {
    serial: []const u8,
    /// `device` when usable; otherwise `offline`, `unauthorized` and the like.
    state: []const u8,
};

/// The devices `adb devices` lists in `out` (slices of it, in `buf`); the header and `*` daemon lines are skipped.
pub fn parseDevices(out: []const u8, buf: []Device) []Device {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len == 0 or line[0] == '*' or std.mem.startsWith(u8, line, "List of devices")) continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const serial = words.next() orelse continue;
        const state = words.next() orelse continue;
        if (n == buf.len) break;
        buf[n] = .{ .serial = serial, .state = state };
        n += 1;
    }
    return buf[0..n];
}

/// Which device to use, or why none can be.
pub const Choice = union(enum) {
    serial: []const u8,
    /// Nothing is listed at all.
    none,
    /// Devices are listed but none is usable; the first such one.
    not_ready: Device,
    /// `ANDROID_SERIAL` names a device that is not listed in state `device`.
    serial_missing: []const u8,
    /// Several are usable and `ANDROID_SERIAL` does not say which.
    several,
};

/// The device to run on among `devices`: `wanted` (`ANDROID_SERIAL`) when set, else the only usable one.
pub fn chooseDevice(devices: []const Device, wanted: ?[]const u8) Choice {
    if (wanted) |w| {
        for (devices) |d| if (std.mem.eql(u8, d.serial, w) and std.mem.eql(u8, d.state, "device")) return .{ .serial = w };
        return .{ .serial_missing = w };
    }
    var usable: ?[]const u8 = null;
    for (devices) |d| {
        if (!std.mem.eql(u8, d.state, "device")) continue;
        if (usable != null) return .several;
        usable = d.serial;
    }
    if (usable) |s| return .{ .serial = s };
    if (devices.len != 0) return .{ .not_ready = devices[0] };
    return .none;
}

/// The first ABI of the device's `abilist` (comma-separated, preferred first) that `have` holds.
pub fn pickAbi(abilist: []const u8, have: []const Abi) ?Abi {
    var names = std.mem.tokenizeAny(u8, abilist, ", \r\n");
    while (names.next()) |name| {
        for (have) |a| if (std.mem.eql(u8, a.androidName(), name)) return a;
    }
    return null;
}

/// How long the APK run waits for its log line.
const log_wait_ms = 20_000;

/// What the command line asks for: exes to run, or an APK.
const Args = struct {
    platform_tools: ?[]const u8 = null,
    exes: []const Exe,
    apk: ?Apk = null,
    /// `--window`: the window test of the demo APK (`expect` unused).
    window: ?Apk = null,
    /// `--dex <path> yes|no` (with `--apk`): APKs that must, or must not, hold a dex.
    dex: []const Dex = &.{},
    /// `--ime <path>` (with `--window`): the test IME's APK, for the window test's text input part.
    ime: ?[]const u8 = null,
};

/// An APK and whether it must hold a dex.
const Dex = struct { path: []const u8, want: bool };

/// An APK to install and start, and the log line that says its native side ran.
const Apk = struct { path: []const u8, package: []const u8, tag: []const u8, expect: []const u8 };

/// A test exe and the ABI it was built for.
const Exe = struct { abi: Abi, path: []const u8 };

/// The arguments after the program name; null unless they are an optional `--platform-tools <dir>` and one of: at least one
/// `--exe <abi> <path>`, one `--apk <path> <package> <tag> <text>` with any `--dex <path> yes|no`, or one `--window <path>
/// <package> <tag>` with an optional `--ime <path>`.
fn parseArgs(arena: Allocator, argv: []const []const u8) !?Args {
    var args: Args = .{ .exes = &.{} };
    var exes: std.ArrayList(Exe) = .empty;
    var dex: std.ArrayList(Dex) = .empty;
    var i: usize = 0;
    while (i < argv.len) {
        if (std.mem.eql(u8, argv[i], "--platform-tools") and i + 1 < argv.len) {
            args.platform_tools = argv[i + 1];
            i += 2;
        } else if (std.mem.eql(u8, argv[i], "--exe") and i + 2 < argv.len) {
            const abi = std.meta.stringToEnum(Abi, argv[i + 1]) orelse return null;
            try exes.append(arena, .{ .abi = abi, .path = argv[i + 2] });
            i += 3;
        } else if (std.mem.eql(u8, argv[i], "--apk") and i + 4 < argv.len and args.apk == null) {
            args.apk = .{ .path = argv[i + 1], .package = argv[i + 2], .tag = argv[i + 3], .expect = argv[i + 4] };
            i += 5;
        } else if (std.mem.eql(u8, argv[i], "--window") and i + 3 < argv.len and args.window == null) {
            args.window = .{ .path = argv[i + 1], .package = argv[i + 2], .tag = argv[i + 3], .expect = "" };
            i += 4;
        } else if (std.mem.eql(u8, argv[i], "--dex") and i + 2 < argv.len) {
            const want = std.mem.eql(u8, argv[i + 2], "yes");
            if (!want and !std.mem.eql(u8, argv[i + 2], "no")) return null;
            try dex.append(arena, .{ .path = argv[i + 1], .want = want });
            i += 3;
        } else if (std.mem.eql(u8, argv[i], "--ime") and i + 1 < argv.len) {
            args.ime = argv[i + 1];
            i += 2;
        } else return null;
    }
    const modes = @as(u8, @intFromBool(exes.items.len != 0)) + @intFromBool(args.apk != null) + @intFromBool(args.window != null);
    if (modes != 1) return null;
    if (dex.items.len != 0 and args.apk == null) return null;
    if (args.ime != null and args.window == null) return null;
    args.exes = exes.items;
    args.dex = dex.items;
    return args;
}

/// Where the platform tools are when `-Dandroid-platform-tools` is not given: the pinned SDK under `C:\tools` (reached as
/// `/mnt/c/tools` from WSL), as wgz's `-Dandroid-ndk` pins the NDK.
const default_platform_tools = if (builtin.os.tag == .windows) "C:\\tools\\android-sdk\\platform-tools" else "/mnt/c/tools/android-sdk/platform-tools";

/// `adb` or `adb.exe` in `dir`, if either exists.
fn adbIn(arena: Allocator, io: std.Io, dir: []const u8) !?[]const u8 {
    for ([_][]const u8{ "adb", "adb.exe" }) |name| {
        const p = try std.fs.path.join(arena, &.{ dir, name });
        std.Io.Dir.cwd().access(io, p, .{}) catch continue;
        return p;
    }
    return null;
}

/// The `adb` to use (see the file comment), or null with nothing found.
fn findAdb(arena: Allocator, io: std.Io, env: *const std.process.Environ.Map, platform_tools: ?[]const u8) !?[]const u8 {
    if (platform_tools) |dir| return adbIn(arena, io, dir);
    if (try adbIn(arena, io, default_platform_tools)) |p| return p;
    var dirs = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", std.fs.path.delimiter);
    while (dirs.next()) |dir| if (try adbIn(arena, io, dir)) |p| return p;
    return null;
}

/// Whether `logcat -d -s` output `out` has a line under `tag` that holds `text`.
pub fn logHas(out: []const u8, tag: []const u8, text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, text) orelse continue;
        const head = line[0..at];
        // `<date> <time> <pid> <tid> <level> <tag>: <text>`
        const colon = std.mem.lastIndexOf(u8, head, ": ") orelse continue;
        if (std.mem.endsWith(u8, head[0..colon], tag) and (colon == tag.len or head[colon - tag.len - 1] == ' ')) return true;
    }
    return false;
}

/// What the window demo logs each time its surface is configured: `rendering <w>x<h> on device <hex id>, frame <n>`.
pub const Rendering = struct { width: u32, height: u32, device: u64, frame: u64 };

/// The `rendering` lines under `tag` in `logcat -d` output `out`, in order, as many as `buf` holds.
pub fn parseRenderings(out: []const u8, tag: []const u8, buf: []Rendering) []Rendering {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        if (n == buf.len) break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        const marker = "rendering ";
        if (!logHas(line, tag, marker)) continue;
        const at = std.mem.indexOf(u8, line, marker).? + marker.len;
        var it = std.mem.tokenizeAny(u8, line[at..], "x ,");
        const w = std.fmt.parseInt(u32, it.next() orelse continue, 10) catch continue;
        const h = std.fmt.parseInt(u32, it.next() orelse continue, 10) catch continue;
        if (!std.mem.eql(u8, it.next() orelse "", "on") or !std.mem.eql(u8, it.next() orelse "", "device")) continue;
        const dev = std.fmt.parseInt(u64, it.next() orelse continue, 16) catch continue;
        if (!std.mem.eql(u8, it.next() orelse "", "frame")) continue;
        const frame = std.fmt.parseInt(u64, it.next() orelse continue, 10) catch continue;
        buf[n] = .{ .width = w, .height = h, .device = dev, .frame = frame };
        n += 1;
    }
    return buf[0..n];
}

/// What the window demo logs for each pointer event: `pointer <phase> <id> <kind> <x>,<y> buttons <bits> wheel <x>,<y>`.
pub const PointerLine = struct { phase: []const u8, id: u64, kind: []const u8, x: f32, y: f32 };

/// The `pointer` lines under `tag` in `logcat -d` output `out`, in order, as many as `buf` holds.
pub fn parsePointers(out: []const u8, tag: []const u8, buf: []PointerLine) []PointerLine {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        if (n == buf.len) break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        const marker = "pointer ";
        if (!logHas(line, tag, marker)) continue;
        const at = std.mem.indexOf(u8, line, marker).? + marker.len;
        var it = std.mem.tokenizeAny(u8, line[at..], " ,");
        const phase = it.next() orelse continue;
        const id = std.fmt.parseInt(u64, it.next() orelse continue, 10) catch continue;
        const kind = it.next() orelse continue;
        const x = std.fmt.parseFloat(f32, it.next() orelse continue) catch continue;
        const y = std.fmt.parseFloat(f32, it.next() orelse continue) catch continue;
        buf[n] = .{ .phase = phase, .id = id, .kind = kind, .x = x, .y = y };
        n += 1;
    }
    return buf[0..n];
}

/// `lines` as `<phase><id>` words separated by spaces, each run of the same pointer's moves one `move<id>*` (how many moves a
/// gesture gives depends on the device's timing).
pub fn pointerScript(arena: Allocator, lines: []const PointerLine) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (lines, 0..) |l, i| {
        const is_move = std.mem.eql(u8, l.phase, "move");
        if (is_move and i > 0 and std.mem.eql(u8, lines[i - 1].phase, "move") and lines[i - 1].id == l.id) continue;
        if (out.items.len > 0) try out.append(arena, ' ');
        try out.print(arena, "{s}{d}{s}", .{ l.phase, l.id, if (is_move) "*" else "" });
    }
    return out.items;
}

/// The window demo's `key <phase> <key> char <c> mods <m> repeat <r>` and `focus <bool>` lines under `tag` in `logcat -d` output
/// `out`, in order, as `<phase> <key> <c> <m>` and `focus <bool>`; auto-repeats are left out (how many come depends on timing).
pub fn keyLines(arena: Allocator, out: []const u8, tag: []const u8) ![]const []const u8 {
    var got: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (logHas(line, tag, "focus ")) {
            try got.append(arena, line[std.mem.indexOf(u8, line, "focus ").?..]);
            continue;
        }
        if (!logHas(line, tag, "key ")) continue;
        var it = std.mem.tokenizeScalar(u8, line[std.mem.indexOf(u8, line, "key ").? + "key ".len ..], ' ');
        var f: [9][]const u8 = undefined;
        var n: usize = 0;
        while (it.next()) |w| : (n += 1) {
            if (n == f.len) break;
            f[n] = w;
        }
        // phase key "char" c "mods" m "repeat" r
        if (n != 8 or !std.mem.eql(u8, f[2], "char") or !std.mem.eql(u8, f[4], "mods") or !std.mem.eql(u8, f[6], "repeat")) continue;
        if (std.mem.eql(u8, f[7], "true")) continue;
        try got.append(arena, try std.fmt.allocPrint(arena, "{s} {s} {s} {s}", .{ f[0], f[1], f[3], f[5] }));
    }
    return got.items;
}

/// How many entries of the zip `bytes` (an APK) are dex files (`*.dex`), from its central directory; null when it is not a zip
/// without ZIP64 records.
pub fn dexEntries(bytes: []const u8) ?usize {
    const zip = std.zip;
    const end_at = std.mem.findLast(u8, bytes, &zip.end_record_sig) orelse return null;
    if (bytes.len - end_at < @sizeOf(zip.EndRecord)) return null;
    const end = std.mem.bytesToValue(zip.EndRecord, bytes[end_at..][0..@sizeOf(zip.EndRecord)]);
    var at: usize = end.central_directory_offset;
    var n: usize = 0;
    for (0..end.record_count_total) |_| {
        if (at > bytes.len or bytes.len - at < @sizeOf(zip.CentralDirectoryFileHeader)) return null;
        const cd = std.mem.bytesToValue(zip.CentralDirectoryFileHeader, bytes[at..][0..@sizeOf(zip.CentralDirectoryFileHeader)]);
        if (!std.mem.eql(u8, &cd.signature, &zip.central_file_header_sig)) return null;
        const name_at = at + @sizeOf(zip.CentralDirectoryFileHeader);
        if (bytes.len - name_at < cd.filename_len) return null;
        n += @intFromBool(std.mem.endsWith(u8, bytes[name_at..][0..cd.filename_len], ".dex"));
        at = name_at + @as(usize, cd.filename_len) + cd.extra_len + cd.comment_len;
    }
    return n;
}

/// The window demo's `text <hex>`, `preedit ...` and `focus <bool>` lines under `tag` in `logcat -d` output `out`, in order, as
/// what follows the tag.
pub fn imeLines(arena: Allocator, out: []const u8, tag: []const u8) ![]const []const u8 {
    var got: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        for ([_][]const u8{ "text ", "preedit ", "focus " }) |word| {
            if (!logHas(line, tag, word)) continue;
            try got.append(arena, line[std.mem.indexOf(u8, line, word).?..]);
            break;
        }
    }
    return got.items;
}

/// The physical size in `wm size` output (`Physical size: 1080x2400`, maybe followed by an override).
pub fn physicalSize(out: []const u8) ?[2]u32 {
    const key = "Physical size: ";
    const at = (std.mem.indexOf(u8, out, key) orelse return null) + key.len;
    var it = std.mem.tokenizeAny(u8, out[at..], "x\r\n ");
    const w = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    const h = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    return .{ w, h };
}

/// A screenshot as `screencap` without `-p` writes it: RGBA texels, rows top to bottom in the display's current orientation.
pub const Screencap = struct { width: u32, height: u32, pixels: []const u8 };

/// The screenshot in `raw`: a header of width, height and format (and, from Android 10, the data space), each a little-endian
/// `u32`, then the texels. Null unless the format is RGBA_8888 (1) and the sizes agree.
pub fn parseScreencap(raw: []const u8) ?Screencap {
    if (raw.len < 12) return null;
    const w = std.mem.readInt(u32, raw[0..4], .little);
    const h = std.mem.readInt(u32, raw[4..8], .little);
    if (std.mem.readInt(u32, raw[8..12], .little) != 1) return null;
    const bytes = @as(usize, w) * h * 4;
    for ([_]usize{ 16, 12 }) |header| {
        if (raw.len == header + bytes) return .{ .width = w, .height = h, .pixels = raw[header..] };
    }
    return null;
}

/// Whether `shot` shows the window demo's frame upright: its white square (256 pixels on a side, an eighth of the width and a
/// quarter of the height in from the top-left corner) is there, and not in any of the three places a frame turned or mirrored
/// would put it.
pub fn upright(shot: Screencap) bool {
    const w = shot.width;
    const h = shot.height;
    if (w < 768 or h < 768) return false; // smaller, the square and its mirrored places overlap
    const near_x = w / 8 + 128;
    const near_y = h / 4 + 128;
    const far_x = w - 1 - near_x;
    const far_y = h - 1 - near_y;
    return white(shot, near_x, near_y) and !white(shot, far_x, near_y) and !white(shot, near_x, far_y) and !white(shot, far_x, far_y);
}

fn white(shot: Screencap, x: u32, y: u32) bool {
    const p = shot.pixels[(@as(usize, y) * shot.width + x) * 4 ..][0..3];
    return p[0] > 240 and p[1] > 240 and p[2] > 240;
}

/// The window test (`test-android-window`): installs and starts the demo APK and drives it through HOME and back, a `wm size`,
/// a rotation, a tap, a swipe, key events, focus loss with keys down and (on an emulator) two fingers and a hardware keyboard,
/// checking its log and screenshots (`docs/design/android.md`, "Tests").
fn runWindow(arena: Allocator, io: std.Io, adb: []const u8, serial: []const u8, apk: Apk, ime: ?[]const u8) !void {
    const installed = try run(arena, io, &.{ adb, "-s", serial, "install", "-r", "-t", try adbPath(arena, io, adb, apk.path) });
    if (installed.code != 0) fail("{s}: adb install {s} exited {d}: {s}{s}", .{ serial, apk.path, installed.code, installed.out, installed.err });
    // The panel's own size and orientation, locked, before and after (failures included). It is set while the demo is in front:
    // with a launcher that asks for no sensor in front, the window manager would put back the rotation it had saved.
    const display = "wm size reset; cmd window user-rotation lock 0";
    const restore = try std.fmt.allocPrint(arena, display ++ "; cmd statusbar collapse; am force-stop {s}; setprop " ++ demo_text_prop ++ " none", .{apk.package});
    var d: Driver = .{ .arena = arena, .io = io, .adb = adb, .serial = serial, .apk = apk, .restore = restore };
    const listed = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "wm size" });
    const panel = physicalSize(listed.out) orelse fail("{s}: `wm size` said no physical size: {s}", .{ serial, listed.out });
    _ = try run(arena, io, &.{ adb, "-s", serial, "logcat", "-c" });
    try d.shell("setprop " ++ demo_text_prop ++ " none");
    try d.start();
    defer d.shell(d.restore) catch {};
    try d.shell(display);

    const first = try d.waitRendering(panel);
    try d.expectUpright("at start", panel);
    std.debug.print("test-android-window: renders {d}x{d}, upright\n", .{ first.width, first.height });

    try d.shell("input keyevent HOME");
    try d.waitLine("window gone");
    try d.start();
    const back = try d.waitRendering(null);
    if (back.device != first.device) d.die("{s}: after HOME and back the device is {x}, was {x}", .{ serial, back.device, first.device });
    if (back.frame <= first.frame) d.die("{s}: after HOME and back the frame count is {d}, was {d}: the counter did not survive", .{ serial, back.frame, first.frame });
    std.debug.print("test-android-window: HOME and back: device {x} kept, frame count {d} -> {d}\n", .{ back.device, first.frame, back.frame });

    try d.shell("wm size 900x1600");
    const sized = try d.waitRendering(.{ 900, 1600 });
    try d.expectUpright("after wm size", .{ 900, 1600 });
    try d.shell("wm size reset");
    _ = try d.waitRendering(.{ first.width, first.height });
    std.debug.print("test-android-window: wm size: {d}x{d}, upright, and back\n", .{ sized.width, sized.height });

    try d.shell("cmd window user-rotation lock 1");
    const turned = try d.waitRendering(.{ first.height, first.width });
    try d.expectUpright("rotated", .{ first.height, first.width });
    try d.shell("cmd window user-rotation lock 0");
    _ = try d.waitRendering(.{ first.width, first.height });
    std.debug.print("test-android-window: rotation: {d}x{d}, upright, and back\n", .{ turned.width, turned.height });

    // Pointer input through the real input path: `input` injects into the system's dispatcher, the emulator console into the
    // kernel's multi-touch device (`input` has no gesture with two pointers).
    try d.shell("input tap 300 800");
    const tap = try d.expectPointers("input tap", 1, "enter0 down0 up0 leave0");
    d.expectAt("input tap", tap[1], 300, 800);
    std.debug.print("test-android-window: input tap: {s}\n", .{try pointerScript(arena, tap)});

    try d.shell("input swipe 200 1000 800 1000 300");
    const swipe = try d.expectPointers("input swipe", 1, "enter0 down0 move0* up0 leave0");
    d.expectAt("input swipe's down", swipe[1], 200, 1000);
    d.expectAt("input swipe's up", swipe[swipe.len - 2], 800, 1000);
    std.debug.print("test-android-window: input swipe: {d} moves from 200 to 800\n", .{swipe.len - 4});

    const emulator = std.mem.startsWith(u8, serial, "emulator-");
    if (emulator) {
        try d.twoFingers(first.width, first.height);
        const two = try d.expectPointers("two fingers", 2, "enter0 down0 enter1 down1 move0* move1* move0* move1* move0* move1* up0 leave0 up1 leave1");
        d.expectAt("two fingers: the first's down", two[1], 300, 1200);
        d.expectAt("two fingers: the second's down", two[3], 700, 1200);
        d.expectAt("two fingers: the first's up", two[10], 180, 1200);
        d.expectAt("two fingers: the second's up", two[12], 820, 1200);
        std.debug.print("test-android-window: two fingers: {s}\n", .{try pointerScript(arena, two)});
    } else std.debug.print("test-android-window: two fingers: skipped, {s} has no emulator console\n", .{serial});

    // Keys: `input keyevent` injects key codes without scan codes; the emulator console types through its hardware keyboard, with
    // scan codes and the meta state a real keyboard gives. `char` comes from the key character map. The focus changes so far
    // (HOME and back) are not this part's.
    d.keys_seen = (try keyLines(arena, try d.log(), apk.tag)).len;
    try d.shell("input keyevent A ENTER BACK");
    try d.expectKeys("input keyevent A ENTER BACK", .listed, &.{ "down a 97 0", "up a 97 0", "down enter 0 0", "up enter 0 0", "down browser_back 0 0", "up browser_back 0 0" });
    std.debug.print("test-android-window: input keyevent: a, enter and browser_back down and up, char 97 for a\n", .{});
    if (emulator) {
        const r = try run(arena, io, &.{ adb, "-s", serial, "emu", "event", "text", "Hi!" });
        if (r.code != 0 or std.mem.indexOf(u8, r.out, "KO") != null) d.die("{s}: adb emu event text: {s}{s}", .{ serial, r.out, r.err });
        try d.expectKeys("the hardware keyboard's Hi!", .listed, &.{
            "down shift_left 0 1", "down h 72 1",       "up h 72 1",           "up shift_left 0 0",
            "down i 105 0",        "up i 105 0",        "down shift_left 0 1", "down digit1 33 1",
            "up digit1 33 1",      "up shift_left 0 0",
        });
        std.debug.print("test-android-window: hardware keyboard: Hi! as shift_left, h (H), i (i), shift_left, digit1 (!)\n", .{});
    } else std.debug.print("test-android-window: hardware keyboard: skipped, {s} has no emulator console\n", .{serial});
    // Focus goes while keys are down: their releases come before `focus false`. Shift and A are held for 10 s, so their own ups
    // (dropped then, as the keys are no longer down) cannot come before the shade takes focus. The releases are wgz's when the
    // focus callback comes first and the system's cancelled ups when they do, in the system's order: any order.
    try d.shell("input keycombination -t 10000 SHIFT_LEFT A >/dev/null 2>&1 &");
    try d.expectKeys("Shift and A held", .listed, &.{ "down shift_left 0 0", "down a 65 1" });
    try d.shell("cmd statusbar expand-notifications");
    try d.expectKeys("focus lost with keys down", .any, &.{ "up a 65 1", "up shift_left 0 0" });
    try d.expectKeys("focus lost after the releases", .listed, &.{"focus false"});
    try d.shell("cmd statusbar collapse");
    try d.expectKeys("focus back", .listed, &.{"focus true"});
    try d.expectNoMoreKeys("focus back");
    std.debug.print("test-android-window: focus lost with shift_left and a down: both released, then focus false; focus true\n", .{});

    if (ime) |path| try d.textInput(path);
}

/// The system property that turns the window demo's text input on and off, moves its caret, cancels its composition and makes it
/// quit (`src/demo_android.zig`).
const demo_text_prop = "debug.wgz.demo";
/// The test IME (`tests/android_ime`) and the log tag it writes under.
const test_ime = "dev.wgz.testime/.TestIme";
const test_ime_tag = "wgz_testime";

/// `runWindow`'s steps on one device.
const Driver = struct {
    arena: Allocator,
    io: std.Io,
    adb: []const u8,
    serial: []const u8,
    apk: Apk,
    /// The shell command that puts the display back, run at the end and before any failure.
    restore: []const u8,
    /// The `rendering` lines `waitRendering` has taken.
    seen: usize = 0,
    /// The `pointer` lines `expectPointers` has taken.
    pointers_seen: usize = 0,
    /// The `key` and `focus` lines `expectKeys` has taken.
    keys_seen: usize = 0,
    /// The `text`, `preedit` and `focus` lines `expectIme` has taken.
    ime_seen: usize = 0,
    /// The test IME's log lines `waitIme` has taken.
    testime_seen: usize = 0,

    /// Text input through the test IME at `ime_apk`, selected for the part and the previous IME put back after it: `input text`
    /// types no text while text input is off and does once it is on; the IME is started, shown and told the caret; a Korean
    /// syllable composes and commits after an empty preedit; finishing keeps the composition, a selection moves its cursor, and
    /// deleting is Backspace; a cancel discards and silences the connection that composed; focus loss commits wgz's copy before
    /// `focus false` and the old connection cannot commit it again; text input off discards and hides the IME.
    fn textInput(d: *Driver, ime_apk: []const u8) !void {
        const installed = try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "install", "-r", "-t", try adbPath(d.arena, d.io, d.adb, ime_apk) });
        if (installed.code != 0) d.die("{s}: adb install {s} exited {d}: {s}{s}", .{ d.serial, ime_apk, installed.code, installed.out, installed.err });
        const prev = try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "shell", "-T", "settings get secure default_input_method" });
        const old = std.mem.trim(u8, prev.out, " \r\n");
        if (old.len != 0 and !std.mem.eql(u8, old, "null")) d.restore = try std.fmt.allocPrint(d.arena, "{s}; ime set {s}", .{ d.restore, old });
        try d.shell("ime enable " ++ test_ime ++ " && ime set " ++ test_ime ++ " && logcat -b crash -c");
        d.keys_seen = (try keyLines(d.arena, try d.log(), d.apk.tag)).len;
        d.ime_seen = (try imeLines(d.arena, try d.log(), d.apk.tag)).len;
        d.testime_seen = (try d.logOf(test_ime_tag)).len;

        try d.shell("input text ab");
        try d.expectKeys("input text ab with text input off", .listed, &.{ "down a 97 0", "up a 97 0", "down b 98 0", "up b 98 0" });
        try d.expectNoMoreIme("input text ab with text input off");

        try d.shell("setprop " ++ demo_text_prop ++ " on");
        try d.waitIme("start type 1");
        try d.waitIme("shown");
        try d.waitIme("caret 100 300 360");
        try d.shell("setprop " ++ demo_text_prop ++ " moved");
        try d.waitIme("caret 200 500 560");
        std.debug.print("test-android-window: text input on: the IME started as text, shown, the caret at 100,300 to 360, then 200,500\n", .{});

        try d.shell("input text hi");
        try d.expectKeys("input text hi", .listed, &.{ "down h 104 0", "up h 104 0", "down i 105 0", "up i 105 0" });
        try d.expectIme("input text hi", &.{ "text 68", "text 69" });
        std.debug.print("test-android-window: input text hi: the keys, and text h and i\n", .{});

        for ([_][]const u8{ "314e", "d558", "d55c" }) |syllable| try d.imeOp("compose", syllable, "");
        try d.imeOp("commit", "d55c", "");
        try d.expectIme("composing 한", &.{ "preedit 314e 3..3", "preedit d558 3..3", "preedit d55c 3..3", "preedit -", "text d55c" });
        std.debug.print("test-android-window: ㅎ 하 한 composed, then an empty preedit and 한 committed\n", .{});

        try d.imeOp("compose", "61,62", "");
        try d.imeOp("select", "", "--ei n 0 --ei cursor 1");
        try d.imeOp("finish", "", "");
        try d.expectIme("finishing ab", &.{ "preedit 61.62 2..2", "preedit 61.62 0..1", "preedit -", "text 61", "text 62" });
        try d.imeOp("delete", "", "--ei n 1 --ei after 1");
        try d.expectKeys("deleting one each side of the caret", .listed, &.{ "down backspace 0 0", "up backspace 0 0", "down delete 0 0", "up delete 0 0" });
        std.debug.print("test-android-window: ab selected and finished as text; deleting is Backspace and Delete\n", .{});

        try d.imeOp("compose", "ac00", "");
        try d.expectIme("composing 가", &.{"preedit ac00 3..3"});
        try d.shell("setprop " ++ demo_text_prop ++ " cancel1");
        try d.expectIme("cancelling", &.{"preedit -"});
        try d.waitIme("start type 1");
        try d.imeOp("stale", "ac00", "");
        try d.imeOp("commit", "7a", "");
        try d.expectIme("committing after the cancel", &.{"text 7a"});
        try d.expectNoMoreIme("the cancel");
        std.debug.print("test-android-window: cancel: an empty preedit, the IME restarted, the old connection's commit dropped\n", .{});

        try d.imeOp("compose", "d55c", "");
        try d.expectIme("composing 한 again", &.{"preedit d55c 3..3"});
        try d.shell("cmd statusbar expand-notifications");
        try d.expectIme("focus lost while composing", &.{ "preedit -", "text d55c", "focus false" });
        try d.imeOp("stale", "d55c", "");
        try d.shell("cmd statusbar collapse");
        try d.expectIme("focus back", &.{"focus true"});
        try d.waitIme("start type 1");
        try d.imeOp("commit", "71", "");
        try d.expectIme("committing after focus came back", &.{"text 71"});
        try d.expectNoMoreIme("focus back");
        std.debug.print("test-android-window: focus loss commits 한 before focus false; the old connection's commit dropped; a new one works\n", .{});

        try d.imeOp("compose", "b098", "");
        try d.expectIme("composing 나", &.{"preedit b098 3..3"});
        try d.shell("setprop " ++ demo_text_prop ++ " off");
        try d.expectIme("text input off", &.{"preedit -"});
        try d.waitIme("hidden");
        d.keys_seen = (try keyLines(d.arena, try d.log(), d.apk.tag)).len;
        try d.shell("input text c");
        try d.expectKeys("input text c with text input off again", .listed, &.{ "down c 99 0", "up c 99 0" });
        try d.expectNoMoreIme("text input off");
        std.debug.print("test-android-window: text input off: an empty preedit, the IME hidden, keys type no text\n", .{});

        // The activity finishing with the view made: the host detaches it in `onDestroy`, which the window going follows.
        try d.shell("setprop " ++ demo_text_prop ++ " quit");
        try d.waitLine("closing");
        var waited: u32 = 0;
        while (true) : (waited += 250) {
            const acts = try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "shell", "-T", "dumpsys window windows" });
            if (std.mem.indexOf(u8, acts.out, d.apk.package) == null) break;
            if (waited >= log_wait_ms) d.die("{s}: the demo quit but its window is still listed after {d} ms", .{ d.serial, log_wait_ms });
            try d.io.sleep(.fromMilliseconds(250), .awake);
        }
        const crashes = try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "logcat", "-d", "-b", "crash" });
        if (std.mem.indexOf(u8, crashes.out, d.apk.package) != null) d.die("{s}: the demo crashed:\n{s}", .{ d.serial, crashes.out });
        std.debug.print("test-android-window: quit with text input made: the activity finished, no crash\n", .{});
    }

    /// `logcat -d -s <tag>:V`, as lines.
    fn logOf(d: Driver, tag: []const u8) ![]const []const u8 {
        const filter = try std.fmt.allocPrint(d.arena, "{s}:V", .{tag});
        const out = (try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "logcat", "-d", "-s", filter })).out;
        var lines: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, out, '\n');
        while (it.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            const marker = try std.fmt.allocPrint(d.arena, " {s}: ", .{tag});
            if (std.mem.indexOf(u8, line, marker) != null) try lines.append(d.arena, line);
        }
        return lines.items;
    }

    /// Waits for a test IME line holding `text` after those taken, and takes every line up to it.
    fn waitIme(d: *Driver, text: []const u8) !void {
        var waited: u32 = 0;
        while (true) : (waited += 250) {
            const lines = try d.logOf(test_ime_tag);
            for (lines[@min(d.testime_seen, lines.len)..], d.testime_seen..) |l, i| {
                if (std.mem.indexOf(u8, l, text) == null) continue;
                d.testime_seen = i + 1;
                return;
            }
            if (waited >= log_wait_ms) d.die("{s}: the test IME logged no \"{s}\" in {d} ms; its log:\n{s}", .{ d.serial, text, log_wait_ms, try std.mem.join(d.arena, "\n", lines) });
            try d.io.sleep(.fromMilliseconds(250), .awake);
        }
    }

    /// Has the test IME do `op` with the code points `hex` and the further `am` extras `extra`, and waits until it has.
    fn imeOp(d: *Driver, op: []const u8, hex: []const u8, extra: []const u8) !void {
        const text = if (hex.len == 0) "" else try std.fmt.allocPrint(d.arena, " --es text {s}", .{hex});
        try d.shell(try std.fmt.allocPrint(d.arena, "am broadcast -a dev.wgz.testime.OP -p dev.wgz.testime --es op {s}{s} {s} >/dev/null", .{ op, text, extra }));
        try d.waitIme(try std.fmt.allocPrint(d.arena, "op {s} done", .{op}));
    }

    /// Waits for `want.len` `imeLines` after those taken, takes them, and fails unless they are `want`.
    fn expectIme(d: *Driver, what: []const u8, want: []const []const u8) !void {
        var waited: u32 = 0;
        while (true) : (waited += 250) {
            const all = try imeLines(d.arena, try d.log(), d.apk.tag);
            const got = all[@min(d.ime_seen, all.len)..];
            if (got.len >= want.len) {
                d.ime_seen += want.len;
                for (got[0..want.len], want) |g, w| {
                    if (!std.mem.eql(u8, g, w)) d.die("{s}: {s} gave \"{s}\", not \"{s}\"", .{ d.serial, what, try std.mem.join(d.arena, ", ", got), try std.mem.join(d.arena, ", ", want) });
                }
                return;
            }
            if (waited >= log_wait_ms) d.die("{s}: {s}: {d} of {d} text, preedit and focus lines in {d} ms: \"{s}\"", .{ d.serial, what, got.len, want.len, log_wait_ms, try std.mem.join(d.arena, ", ", got) });
            try d.io.sleep(.fromMilliseconds(250), .awake);
        }
    }

    /// Fails if an `imeLines` line comes after those taken, within half a second.
    fn expectNoMoreIme(d: *Driver, after: []const u8) !void {
        try d.io.sleep(.fromMilliseconds(500), .awake);
        const all = try imeLines(d.arena, try d.log(), d.apk.tag);
        if (all.len > d.ime_seen) d.die("{s}: after {s}, more: \"{s}\"", .{ d.serial, after, try std.mem.join(d.arena, ", ", all[d.ime_seen..]) });
    }

    /// Puts the display back and fails.
    fn die(d: Driver, comptime fmt: []const u8, args: anytype) noreturn {
        _ = run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "shell", "-T", d.restore }) catch {};
        fail(fmt, args);
    }

    fn shell(d: Driver, cmd: []const u8) !void {
        const r = try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "shell", "-T", cmd });
        if (r.code != 0) fail("{s}: `{s}` exited {d}: {s}{s}", .{ d.serial, cmd, r.code, r.out, r.err });
    }

    fn start(d: Driver) !void {
        const component = try std.fmt.allocPrint(d.arena, "{s}/android.app.NativeActivity", .{d.apk.package});
        const started = try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "shell", "-T", "am", "start", "-W", "-n", component });
        if (started.code != 0 or std.mem.indexOf(u8, started.out, "Error") != null) d.die("{s}: am start {s}: {s}{s}", .{ d.serial, component, started.out, started.err });
    }

    fn log(d: Driver) ![]const u8 {
        const filter = try std.fmt.allocPrint(d.arena, "{s}:V", .{d.apk.tag});
        return (try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "logcat", "-d", "-s", filter })).out;
    }

    /// Waits for a `rendering` line after the `seen` the driver has taken (of `size`, when given; a change can configure the
    /// surface more than once, as when a rotation's new transform follows its new size) and answers it, taking every line up to it.
    fn waitRendering(d: *Driver, size: ?[2]u32) !Rendering {
        var waited: u32 = 0;
        while (true) : (waited += 250) {
            const out = try d.log();
            var buf: [64]Rendering = undefined;
            const got = parseRenderings(out, d.apk.tag, &buf);
            for (got[@min(d.seen, got.len)..], d.seen..) |r, i| {
                if (size) |s| if (r.width != s[0] or r.height != s[1]) continue;
                d.seen = i + 1;
                return r;
            }
            if (waited >= log_wait_ms) {
                if (size) |s| d.die("{s}: no rendering {d}x{d} under {s} in {d} ms; the log:\n{s}", .{ d.serial, s[0], s[1], d.apk.tag, log_wait_ms, out });
                d.die("{s}: no new rendering line under {s} in {d} ms; the log:\n{s}", .{ d.serial, d.apk.tag, log_wait_ms, out });
            }
            try d.io.sleep(.fromMilliseconds(250), .awake);
        }
    }

    fn waitLine(d: Driver, text: []const u8) !void {
        var waited: u32 = 0;
        while (true) : (waited += 250) {
            const out = try d.log();
            if (logHas(out, d.apk.tag, text)) return;
            if (waited >= log_wait_ms) d.die("{s}: no \"{s}\" under {s} in {d} ms; the log:\n{s}", .{ d.serial, text, d.apk.tag, log_wait_ms, out });
            try d.io.sleep(.fromMilliseconds(250), .awake);
        }
    }

    /// Waits for the `pointer` lines after those taken to hold `leaves` leaves, takes them, and fails unless their
    /// `pointerScript` is `want`.
    fn expectPointers(d: *Driver, what: []const u8, leaves: usize, want: []const u8) ![]const PointerLine {
        var waited: u32 = 0;
        while (true) : (waited += 250) {
            const out = try d.log();
            const buf = try d.arena.alloc(PointerLine, 4096);
            const all = parsePointers(out, d.apk.tag, buf);
            const got = all[@min(d.pointers_seen, all.len)..];
            var n: usize = 0;
            for (got) |l| n += @intFromBool(std.mem.eql(u8, l.phase, "leave"));
            if (n >= leaves) {
                d.pointers_seen = all.len;
                const script = try pointerScript(d.arena, got);
                if (!std.mem.eql(u8, script, want)) d.die("{s}: {s} gave \"{s}\", not \"{s}\"", .{ d.serial, what, script, want });
                return got;
            }
            if (waited >= log_wait_ms) d.die("{s}: {s}: {d} of {d} leaves under {s} in {d} ms; the log:\n{s}", .{ d.serial, what, n, leaves, d.apk.tag, log_wait_ms, out });
            try d.io.sleep(.fromMilliseconds(250), .awake);
        }
    }

    /// Waits for `want.len` `keyLines` after those taken, takes them, and fails unless they are `want`, in its order or, when
    /// `order` is `.any`, in any.
    fn expectKeys(d: *Driver, what: []const u8, order: enum { listed, any }, want: []const []const u8) !void {
        var waited: u32 = 0;
        while (true) : (waited += 250) {
            const out = try d.log();
            const all = try keyLines(d.arena, out, d.apk.tag);
            const got = all[@min(d.keys_seen, all.len)..];
            if (got.len >= want.len) {
                const taken = try d.arena.dupe([]const u8, got[0..want.len]);
                d.keys_seen += want.len;
                const expected = try d.arena.dupe([]const u8, want);
                if (order == .any) for ([_][][]const u8{ taken, expected }) |list| {
                    std.mem.sort([]const u8, list, {}, lessThan);
                };
                const same = for (taken, expected) |g, w| {
                    if (!std.mem.eql(u8, g, w)) break false;
                } else true;
                if (!same) d.die("{s}: {s} gave \"{s}\", not \"{s}\"", .{ d.serial, what, try std.mem.join(d.arena, ", ", got), try std.mem.join(d.arena, ", ", want) });
                return;
            }
            if (waited >= log_wait_ms) d.die("{s}: {s}: {d} of {d} key and focus lines under {s} in {d} ms; the log:\n{s}", .{ d.serial, what, got.len, want.len, d.apk.tag, log_wait_ms, out });
            try d.io.sleep(.fromMilliseconds(250), .awake);
        }
    }

    fn lessThan(_: void, a: []const u8, b: []const u8) bool {
        return std.mem.order(u8, a, b) == .lt;
    }

    /// Fails if a `keyLines` line comes after those taken, within half a second.
    fn expectNoMoreKeys(d: *Driver, after: []const u8) !void {
        try d.io.sleep(.fromMilliseconds(500), .awake);
        const all = try keyLines(d.arena, try d.log(), d.apk.tag);
        if (all.len > d.keys_seen) d.die("{s}: after {s}, more: \"{s}\"", .{ d.serial, after, try std.mem.join(d.arena, ", ", all[d.keys_seen..]) });
    }

    /// Fails unless `l` is a touch at `x`, `y` (to the pixel the log rounds to).
    fn expectAt(d: Driver, what: []const u8, l: PointerLine, x: f32, y: f32) void {
        if (!std.mem.eql(u8, l.kind, "touch") or @abs(l.x - x) > 1 or @abs(l.y - y) > 1) {
            d.die("{s}: {s} was a {s} at {d},{d}, not a touch at {d},{d}", .{ d.serial, what, l.kind, l.x, l.y, x, y });
        }
    }

    /// Two fingers on the emulator's touchscreen through its console (`adb emu event send`, multi-touch protocol B, positions in
    /// the device's 0 to 32767 range over the `width` x `height` display): down at 300,1200 and 700,1200, three steps of 40
    /// pixels apart, then lifted one after the other.
    fn twoFingers(d: Driver, width: u32, height: u32) !void {
        const fx = struct {
            fn x(v: u32, w: u32) u32 {
                return v * 32767 / w;
            }
        }.x;
        const y = fx(1200, height);
        // The touchscreen has a pressure axis, and a contact that reports none is hovering to the system (no `down`, only hover moves).
        const pressed = "EV_ABS:ABS_MT_PRESSURE:500";
        try d.emu(&.{ "EV_ABS:ABS_MT_SLOT:0", "EV_ABS:ABS_MT_TRACKING_ID:100", pressed, try d.abs("X", fx(300, width)), try d.abs("Y", y), "EV_SYN:0:0" });
        try d.emu(&.{ "EV_ABS:ABS_MT_SLOT:1", "EV_ABS:ABS_MT_TRACKING_ID:101", pressed, try d.abs("X", fx(700, width)), try d.abs("Y", y), "EV_SYN:0:0" });
        for (1..4) |i| {
            const step: u32 = @intCast(40 * i);
            try d.emu(&.{ "EV_ABS:ABS_MT_SLOT:0", try d.abs("X", fx(300 - step, width)), "EV_ABS:ABS_MT_SLOT:1", try d.abs("X", fx(700 + step, width)), "EV_SYN:0:0" });
        }
        try d.emu(&.{ "EV_ABS:ABS_MT_SLOT:0", "EV_ABS:ABS_MT_TRACKING_ID:-1", "EV_SYN:0:0" });
        try d.emu(&.{ "EV_ABS:ABS_MT_SLOT:1", "EV_ABS:ABS_MT_TRACKING_ID:-1", "EV_SYN:0:0" });
    }

    fn abs(d: Driver, axis: []const u8, v: u32) ![]const u8 {
        return std.fmt.allocPrint(d.arena, "EV_ABS:ABS_MT_POSITION_{s}:{d}", .{ axis, v });
    }

    /// One `adb emu event send` of `events`; the console answers `OK` or `KO: <why>`.
    fn emu(d: Driver, events: []const []const u8) !void {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(d.arena, &.{ d.adb, "-s", d.serial, "emu", "event", "send" });
        try argv.appendSlice(d.arena, events);
        const r = try run(d.arena, d.io, argv.items);
        if (r.code != 0 or std.mem.indexOf(u8, r.out, "KO") != null) d.die("{s}: adb emu event send: {s}{s}", .{ d.serial, r.out, r.err });
    }

    /// Screenshots until one is upright (the compositor may show a frame or two of the change first), failing after a while.
    fn expectUpright(d: Driver, when: []const u8, size: ?[2]u32) !void {
        var waited: u32 = 0;
        while (true) : (waited += 500) {
            const raw = (try run(d.arena, d.io, &.{ d.adb, "-s", d.serial, "exec-out", "screencap" })).out;
            const shot = parseScreencap(raw) orelse d.die("{s}: screencap gave {d} bytes that are not a raw RGBA screenshot", .{ d.serial, raw.len });
            const sized = if (size) |s| shot.width == s[0] and shot.height == s[1] else true;
            if (sized and upright(shot)) return;
            if (waited >= 5000) d.die("{s}: {s}: the {d}x{d} screenshot does not show the frame upright", .{ d.serial, when, shot.width, shot.height });
            try d.io.sleep(.fromMilliseconds(500), .awake);
        }
    }
};

/// A finished command's output and exit code (255 for a signal).
const Ran = struct { out: []const u8, err: []const u8, code: u8 };

fn run(arena: Allocator, io: std.Io, argv: []const []const u8) !Ran {
    const r = try std.process.run(arena, io, .{ .argv = argv });
    return .{ .out = r.stdout, .err = r.stderr, .code = switch (r.term) {
        .exited => |c| c,
        else => 255,
    } };
}

/// Prints to stderr and exits 1.
fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("test-android: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    const argv = try init.minimal.args.toSlice(arena);
    const args = (try parseArgs(arena, argv[1..])) orelse fail("usage: android_test [--platform-tools <dir>] ((--exe <abi> <path>)... | --apk <path> <package> <log tag> <text> (--dex <path> yes|no)... | --window <path> <package> <log tag> [--ime <path>])", .{});

    for (args.dex) |d| {
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, d.path, arena, .unlimited) catch |e| fail("{s}: {t}", .{ d.path, e });
        const n = dexEntries(bytes) orelse fail("{s} is not an APK", .{d.path});
        if ((n != 0) != d.want) fail("{s} holds {d} dex files; it should hold {s}", .{ d.path, n, if (d.want) "one" else "none" });
        std.debug.print("test-android-apk: {s}: {d} dex, as it should\n", .{ d.path, n });
    }

    const adb = (try findAdb(arena, io, env, args.platform_tools)) orelse if (args.platform_tools) |dir|
        fail("no adb in {s} (-Dandroid-platform-tools)", .{dir})
    else
        fail("adb not found in {s} or on PATH; pass -Dandroid-platform-tools=<dir>", .{default_platform_tools});

    const listed = run(arena, io, &.{ adb, "devices" }) catch |e| fail("{s} devices: {t}", .{ adb, e });
    if (listed.code != 0) fail("{s} devices exited {d}: {s}", .{ adb, listed.code, listed.err });
    var dev_buf: [32]Device = undefined;
    const serial = switch (chooseDevice(parseDevices(listed.out, &dev_buf), env.get("ANDROID_SERIAL"))) {
        .serial => |s| s,
        .none => fail("no device attached ({s} devices lists none): start the emulator or connect a phone", .{adb}),
        .not_ready => |d| fail("device {s} is {s}, not ready ({s} devices)", .{ d.serial, d.state, adb }),
        .serial_missing => |s| fail("ANDROID_SERIAL={s} is not an attached device ({s} devices)", .{ s, adb }),
        .several => fail("several devices attached ({s} devices): set ANDROID_SERIAL to one", .{adb}),
    };

    if (args.apk) |apk| return runApk(arena, io, adb, serial, apk);
    if (args.window) |apk| return runWindow(arena, io, adb, serial, apk, args.ime);

    const props = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "getprop ro.product.cpu.abilist; getprop ro.build.version.sdk; getprop ro.product.model" });
    if (props.code != 0) fail("{s}: getprop exited {d}: {s}", .{ serial, props.code, props.err });
    var prop_lines = std.mem.splitScalar(u8, props.out, '\n');
    const abilist = std.mem.trim(u8, prop_lines.next() orelse "", " \r");
    const sdk = std.mem.trim(u8, prop_lines.next() orelse "", " \r");
    const model = std.mem.trim(u8, prop_lines.next() orelse "", " \r");

    const have = try arena.alloc(Abi, args.exes.len);
    for (args.exes, have) |e, *h| h.* = e.abi;
    const abi = pickAbi(abilist, have) orelse fail("{s} ({s}) runs {s}; the test exe was built for none of them (-Dandroid-abi)", .{ serial, model, abilist });
    const exe = for (args.exes) |e| {
        if (e.abi == abi) break e.path;
    } else unreachable;

    const local = try adbPath(arena, io, adb, exe);
    const remote = remote_dir ++ "/wgz_test";
    _ = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "mkdir -p " ++ remote_dir });
    const pushed = try run(arena, io, &.{ adb, "-s", serial, "push", local, remote });
    if (pushed.code != 0) fail("{s}: adb push {s} exited {d}: {s}{s}", .{ serial, local, pushed.code, pushed.out, pushed.err });

    const ran = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", runCommand(env.get("WGZ_VK_FORCE_1_1")) });
    var lines = std.mem.splitScalar(u8, ran.out, '\n');
    while (lines.next()) |line| {
        if (line.len != 0 and !isPassLine(line)) std.debug.print("{s}\n", .{std.mem.trimEnd(u8, line, "\r")});
    }
    if (ran.err.len != 0) std.debug.print("{s}", .{ran.err});
    const where = try std.fmt.allocPrint(arena, "{s} {s} ({s}, API {s})", .{ serial, model, abi.androidName(), sdk });
    const s = parseSummary(ran.out) orelse fail("{s}: the test exe exited {d} without a summary", .{ where, ran.code });
    std.debug.print("test-android: {s}: {d} passed, {d} skipped, {d} failed\n", .{ where, s.passed, s.skipped, s.failed });
    if (s.failed != 0 or ran.code != 0) fail("{s}: failed (exit {d})", .{ where, ran.code });
}

/// The device's shell command that runs the pushed exe, given the host's `WGZ_VK_FORCE_1_1` (`force_1_1`): a `1` there puts the
/// port's devices on the Vulkan 1.1 path on the device too. Zig's runner writes everything to stderr; the shell merges it so the
/// lines keep their order.
fn runCommand(force_1_1: ?[]const u8) []const u8 {
    const prefix = "cd " ++ remote_dir ++ " && chmod 755 wgz_test && ";
    const forced = if (force_1_1) |v| std.mem.eql(u8, v, "1") else false;
    return if (forced) prefix ++ "WGZ_VK_FORCE_1_1=1 ./wgz_test 2>&1" else prefix ++ "./wgz_test 2>&1";
}

/// `path` as `adb` reads it: a Windows adb run from WSL reads Windows paths.
fn adbPath(arena: Allocator, io: std.Io, adb: []const u8, path: []const u8) ![]const u8 {
    if (!(builtin.os.tag == .linux and std.mem.endsWith(u8, adb, ".exe"))) return path;
    const w = try run(arena, io, &.{ "wslpath", "-w", path });
    if (w.code != 0) fail("wslpath -w {s}: {s}", .{ path, w.err });
    return std.mem.trimEnd(u8, w.out, "\r\n");
}

/// Installs `apk`, starts its `NativeActivity` with logcat cleared, waits for its line, and stops it.
fn runApk(arena: Allocator, io: std.Io, adb: []const u8, serial: []const u8, apk: Apk) !void {
    const installed = try run(arena, io, &.{ adb, "-s", serial, "install", "-r", "-t", try adbPath(arena, io, adb, apk.path) });
    if (installed.code != 0) fail("{s}: adb install {s} exited {d}: {s}{s}", .{ serial, apk.path, installed.code, installed.out, installed.err });
    _ = try run(arena, io, &.{ adb, "-s", serial, "logcat", "-c" });
    const component = try std.fmt.allocPrint(arena, "{s}/android.app.NativeActivity", .{apk.package});
    const started = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "am", "start", "-W", "-n", component });
    if (started.code != 0 or std.mem.indexOf(u8, started.out, "Error") != null) fail("{s}: am start {s}: {s}{s}", .{ serial, component, started.out, started.err });
    defer _ = run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "am", "force-stop", apk.package }) catch {};
    const filter = try std.fmt.allocPrint(arena, "{s}:V", .{apk.tag});
    var waited: u32 = 0;
    while (true) : (waited += 500) {
        const log = try run(arena, io, &.{ adb, "-s", serial, "logcat", "-d", "-s", filter });
        if (logHas(log.out, apk.tag, apk.expect)) {
            std.debug.print("test-android-apk: {s}: {s} logged \"{s}\"\n", .{ serial, apk.package, apk.expect });
            return;
        }
        if (waited >= log_wait_ms) fail("{s}: {s} started but logged no \"{s}\" under {s} in {d} ms; its log:\n{s}", .{ serial, apk.package, apk.expect, apk.tag, log_wait_ms, log.out });
        try io.sleep(.fromMilliseconds(500), .awake);
    }
}

test "parseRenderings reads every `rendering` line of the demo, in order" {
    const out =
        \\12-07 15:04:27.185 15834 15879 I wgz_demo: native side up on port, instance ok
        \\12-07 15:04:27.477 15834 15879 I wgz_demo: rendering 1080x2400 on device 7de93b2a0000, frame 0
        \\12-07 15:04:39.078 15834 15879 I wgz_demo: window gone
        \\12-07 15:04:43.376 15834 15879 I wgz_demo: rendering 2400x1080 on device 7de93b2a0000, frame 321
        \\12-07 15:04:43.376 15834 15879 I other: rendering 1x1 on device 1, frame 1
        \\12-07 15:04:44.000 15834 15879 I wgz_demo: rendering 2400x on device 7, frame 3
        \\
    ;
    var buf: [4]Rendering = undefined;
    const got = parseRenderings(out, "wgz_demo", &buf);
    try std.testing.expectEqualSlices(Rendering, &.{
        .{ .width = 1080, .height = 2400, .device = 0x7de93b2a0000, .frame = 0 },
        .{ .width = 2400, .height = 1080, .device = 0x7de93b2a0000, .frame = 321 },
    }, got);
}

test "parseScreencap takes the raw header of 12 or 16 bytes and RGBA pixels, and refuses anything else" {
    var raw: [16 + 2 * 3 * 4]u8 = @splat(7);
    std.mem.writeInt(u32, raw[0..4], 2, .little);
    std.mem.writeInt(u32, raw[4..8], 3, .little);
    std.mem.writeInt(u32, raw[8..12], 1, .little); // RGBA_8888
    const shot = parseScreencap(&raw).?;
    try std.testing.expectEqual(@as(u32, 2), shot.width);
    try std.testing.expectEqual(@as(u32, 3), shot.height);
    try std.testing.expectEqual(@as(usize, 24), shot.pixels.len);
    var old: [12 + 2 * 3 * 4]u8 = @splat(7); // before Android 10, no data space in the header
    @memcpy(old[0..12], raw[0..12]);
    try std.testing.expectEqual(@as(usize, 24), parseScreencap(&old).?.pixels.len);
    try std.testing.expect(parseScreencap(raw[0..20]) == null);
    std.mem.writeInt(u32, raw[8..12], 4, .little); // RGB_565
    try std.testing.expect(parseScreencap(&raw) == null);
}

test "upright finds the demo's white square near the top-left corner and nowhere mirrored" {
    const w = 900;
    const h = 1600;
    const px = try std.testing.allocator.alloc(u8, w * h * 4);
    defer std.testing.allocator.free(px);
    // Blue, with the square where the demo draws it: an eighth of the width and a quarter of the height in, 256 on a side.
    for (0..h) |y| for (0..w) |x| {
        const in = x >= w / 8 and x < w / 8 + 256 and y >= h / 4 and y < h / 4 + 256;
        px[(y * w + x) * 4 ..][0..4].* = if (in) .{ 255, 255, 255, 255 } else .{ 26, 51, 204, 255 };
    };
    try std.testing.expect(upright(.{ .width = w, .height = h, .pixels = px }));
    // The same frame turned half round: the square sits near the bottom-right corner.
    const turned = try std.testing.allocator.alloc(u8, w * h * 4);
    defer std.testing.allocator.free(turned);
    for (0..h) |y| for (0..w) |x| {
        turned[(y * w + x) * 4 ..][0..4].* = px[((h - 1 - y) * w + (w - 1 - x)) * 4 ..][0..4].*;
    };
    try std.testing.expect(!upright(.{ .width = w, .height = h, .pixels = turned }));
}

test "physicalSize reads `wm size`, with or without an override" {
    try std.testing.expectEqual(@as(?[2]u32, .{ 1080, 2400 }), physicalSize("Physical size: 1080x2400\r\n"));
    try std.testing.expectEqual(@as(?[2]u32, .{ 1080, 2400 }), physicalSize("Physical size: 1080x2400\nOverride size: 900x1600\n"));
    try std.testing.expectEqual(@as(?[2]u32, null), physicalSize("no size\n"));
}

test "runCommand passes WGZ_VK_FORCE_1_1=1 on to the device, and nothing else" {
    try std.testing.expectEqualStrings("cd /data/local/tmp/wgz-test && chmod 755 wgz_test && ./wgz_test 2>&1", runCommand(null));
    try std.testing.expectEqualStrings("cd /data/local/tmp/wgz-test && chmod 755 wgz_test && ./wgz_test 2>&1", runCommand("0"));
    try std.testing.expectEqualStrings("cd /data/local/tmp/wgz-test && chmod 755 wgz_test && WGZ_VK_FORCE_1_1=1 ./wgz_test 2>&1", runCommand("1"));
}

test "parseSummary reads Zig's runner, all passed or not, and the port's runner" {
    try std.testing.expectEqual(Summary{ .passed = 393, .skipped = 0, .failed = 0 }, parseSummary("1/393 a...OK\nAll 393 tests passed.\n").?);
    try std.testing.expectEqual(Summary{ .passed = 375, .skipped = 13, .failed = 5 }, parseSummary("x...FAIL (NoAdapter)\r\n375 passed; 13 skipped; 5 failed.\r\n2 errors were logged.\n").?);
    try std.testing.expectEqual(Summary{ .passed = 300, .skipped = 12, .failed = 1 }, parseSummary("port: 300 passed, 1 failed, 10 tests skipped, see src/port/skips.zig (2 more skipped themselves)\n").?);
}

test "parseSummary: none when the exe died before its summary, or the line only looks like one" {
    try std.testing.expectEqual(@as(?Summary, null), parseSummary("1/393 a...OK\n2/393 b...thread 1 panic: reached unreachable\n"));
    try std.testing.expectEqual(@as(?Summary, null), parseSummary("All tests passed.\nx passed; 1 skipped; 0 failed.\n3 passed; 1 skipped; 0 failed. extra\n"));
}

test "isPassLine: only `i/n name...OK`" {
    try std.testing.expect(isPassLine("12/393 gpu_tests.test.x...OK"));
    try std.testing.expect(isPassLine("12/393 gpu_tests.test.x...OK\r"));
    try std.testing.expect(!isPassLine("12/393 gpu_tests.test.x...SKIP"));
    try std.testing.expect(!isPassLine("OK"));
    try std.testing.expect(!isPassLine("/393 x...OK"));
    try std.testing.expect(!isPassLine("trap: i32 div 1 by 0 ...OK and a/b...OK"));
}

test "parseDevices skips the header and daemon lines" {
    var buf: [4]Device = undefined;
    const out = "* daemon not running; starting now at tcp:5037\n* daemon started successfully\nList of devices attached\r\nemulator-5554\tdevice\r\nR5CX\tunauthorized\n\n";
    const got = parseDevices(out, &buf);
    try std.testing.expectEqual(@as(usize, 2), got.len);
    try std.testing.expectEqualStrings("emulator-5554", got[0].serial);
    try std.testing.expectEqualStrings("device", got[0].state);
    try std.testing.expectEqualStrings("R5CX", got[1].serial);
    try std.testing.expectEqualStrings("unauthorized", got[1].state);
    try std.testing.expectEqual(@as(usize, 0), parseDevices("List of devices attached\n\n", &buf).len);
    try std.testing.expectEqual(@as(usize, 1), parseDevices(out, buf[0..1]).len);
}

test "chooseDevice: the only usable one, ANDROID_SERIAL's, or why none" {
    const emu: Device = .{ .serial = "emulator-5554", .state = "device" };
    const phone: Device = .{ .serial = "R5CX", .state = "device" };
    const locked: Device = .{ .serial = "R5CX", .state = "unauthorized" };
    try std.testing.expectEqual(Choice.none, chooseDevice(&.{}, null));
    try std.testing.expectEqualStrings("emulator-5554", chooseDevice(&.{ locked, emu }, null).serial);
    try std.testing.expectEqualStrings("R5CX", chooseDevice(&.{locked}, null).not_ready.serial);
    try std.testing.expectEqual(Choice.several, chooseDevice(&.{ emu, phone }, null));
    try std.testing.expectEqualStrings("R5CX", chooseDevice(&.{ emu, phone }, "R5CX").serial);
    try std.testing.expectEqualStrings("R5CX", chooseDevice(&.{ emu, locked }, "R5CX").serial_missing);
}

test "pickAbi follows the device's order among the exes there are" {
    try std.testing.expectEqual(Abi.x86_64, pickAbi("x86_64,arm64-v8a\r\n", &.{ .arm64, .x86_64 }).?);
    try std.testing.expectEqual(Abi.arm64, pickAbi("x86_64,arm64-v8a", &.{.arm64}).?);
    try std.testing.expectEqual(Abi.arm64, pickAbi("arm64-v8a,armeabi-v7a,armeabi", &.{ .x86_64, .arm64 }).?);
    try std.testing.expectEqual(@as(?Abi, null), pickAbi("arm64-v8a", &.{.x86_64}));
}

test "parseArgs: optional platform tools, then one or more exes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = (try parseArgs(arena.allocator(), &.{ "--platform-tools", "/pt", "--exe", "x86_64", "/a", "--exe", "arm64", "/b" })).?;
    try std.testing.expectEqualStrings("/pt", a.platform_tools.?);
    try std.testing.expectEqual(@as(usize, 2), a.exes.len);
    try std.testing.expectEqual(Abi.arm64, a.exes[1].abi);
    try std.testing.expectEqualStrings("/b", a.exes[1].path);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{}));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--exe", "mips", "/a" }));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--exe", "x86_64" }));
}

test "parseArgs: an APK with its package and the log line, instead of exes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = (try parseArgs(arena.allocator(), &.{ "--apk", "/d.apk", "dev.wgz.demo", "wgz_demo", "native side up" })).?;
    try std.testing.expectEqual(@as(usize, 0), a.exes.len);
    try std.testing.expectEqualStrings("/d.apk", a.apk.?.path);
    try std.testing.expectEqualStrings("dev.wgz.demo", a.apk.?.package);
    try std.testing.expectEqualStrings("wgz_demo", a.apk.?.tag);
    try std.testing.expectEqualStrings("native side up", a.apk.?.expect);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--apk", "/d.apk", "dev.wgz.demo", "wgz_demo" }));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--apk", "/d.apk", "p", "t", "x", "--exe", "x86_64", "/a" }));
}

test "parseArgs: --dex checks go with --apk, --ime with --window" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = (try parseArgs(arena.allocator(), &.{ "--apk", "/p.apk", "dev.wgz.demo.plain", "wgz_demo", "up", "--dex", "/p.apk", "no", "--dex", "/d.apk", "yes" })).?;
    try std.testing.expectEqual(@as(usize, 2), a.dex.len);
    try std.testing.expectEqualStrings("/d.apk", a.dex[1].path);
    try std.testing.expect(!a.dex[0].want and a.dex[1].want);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--apk", "/p.apk", "p", "t", "x", "--dex", "/p.apk", "maybe" }));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--window", "/d.apk", "p", "t", "--dex", "/p.apk", "no" }));
    const w = (try parseArgs(arena.allocator(), &.{ "--window", "/d.apk", "dev.wgz.demo", "wgz_demo", "--ime", "/ime.apk" })).?;
    try std.testing.expectEqualStrings("/ime.apk", w.ime.?);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--apk", "/p.apk", "p", "t", "x", "--ime", "/ime.apk" }));
}

test "dexNames: the dex entries of a zip's central directory" {
    const gpa = std.testing.allocator;
    var zip_bytes: std.ArrayList(u8) = .empty;
    defer zip_bytes.deinit(gpa);
    const names = [_][]const u8{ "AndroidManifest.xml", "classes.dex", "lib/x86_64/libwgz_demo.so", "classes2.dex" };
    var central: std.ArrayList(u8) = .empty;
    defer central.deinit(gpa);
    for (names) |n| {
        var cd: std.zip.CentralDirectoryFileHeader = std.mem.zeroes(std.zip.CentralDirectoryFileHeader);
        cd.signature = std.zip.central_file_header_sig;
        cd.filename_len = @intCast(n.len);
        try central.appendSlice(gpa, std.mem.asBytes(&cd));
        try central.appendSlice(gpa, n);
    }
    try zip_bytes.appendSlice(gpa, central.items);
    var end: std.zip.EndRecord = std.mem.zeroes(std.zip.EndRecord);
    end.signature = std.zip.end_record_sig;
    end.record_count_disk = names.len;
    end.record_count_total = names.len;
    end.central_directory_size = @intCast(central.items.len);
    try zip_bytes.appendSlice(gpa, std.mem.asBytes(&end));
    try std.testing.expectEqual(@as(?usize, 2), dexEntries(zip_bytes.items));
    try std.testing.expectEqual(@as(?usize, null), dexEntries("not a zip"));
}

test "imeLines: the demo's text, preedit and focus lines, in order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out =
        \\12-07 15:04:27.185 15834 15879 I wgz_demo: key down a char 97 mods 0 repeat false
        \\12-07 15:04:27.186 15834 15879 I wgz_demo: text 61
        \\12-07 15:04:27.187 15834 15879 I wgz_demo: preedit d558 3..3
        \\12-07 15:04:27.188 15834 15879 I other: text 62
        \\12-07 15:04:27.189 15834 15879 I wgz_demo: preedit -
        \\12-07 15:04:27.190 15834 15879 I wgz_demo: focus false
        \\12-07 15:04:27.191 15834 15879 I wgz_demo: ime on
        \\
    ;
    const got = try imeLines(arena.allocator(), out, "wgz_demo");
    try std.testing.expectEqual(@as(usize, 4), got.len);
    try std.testing.expectEqualStrings("text 61", got[0]);
    try std.testing.expectEqualStrings("preedit d558 3..3", got[1]);
    try std.testing.expectEqualStrings("preedit -", got[2]);
    try std.testing.expectEqualStrings("focus false", got[3]);
}

test "parseArgs: --window takes the APK, its package and log tag, alone" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = (try parseArgs(arena.allocator(), &.{ "--window", "/d.apk", "dev.wgz.demo", "wgz_demo" })).?;
    try std.testing.expectEqualStrings("/d.apk", a.window.?.path);
    try std.testing.expectEqualStrings("wgz_demo", a.window.?.tag);
    try std.testing.expect(a.apk == null and a.exes.len == 0);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--window", "/d.apk", "p", "t", "--apk", "/d.apk", "p", "t", "x" }));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--window", "/d.apk", "p" }));
}

test "logHas finds the line under its tag in `logcat -d -s` output" {
    const out = "--------- beginning of main\n12-07 04:10:00.000  1234  1234 I wgz_demo: native side up on wgpu_native, instance ok\r\n";
    try std.testing.expect(logHas(out, "wgz_demo", "native side up"));
    try std.testing.expect(!logHas(out, "wgz", "native side up"));
    try std.testing.expect(!logHas(out, "wgz_demo", "window created"));
}

test "parsePointers reads the demo's pointer lines under its tag" {
    const out = "12-07 15:42:43.430 30479 30528 I wgz_demo: pointer enter 0 touch 300,800 buttons 0 wheel 0,0\r\n" ++
        "12-07 15:42:43.430 30479 30479 I wgz     : motion 0000\n" ++
        "12-07 15:42:43.430 30479 30528 I wgz_demo: pointer wheel 2147483648 mouse 400,900 buttons 0 wheel -0.5,1\n" ++
        "12-07 15:42:43.430 30479 30528 I other: pointer down 1 touch 1,1 buttons 1 wheel 0,0\n" ++
        "12-07 15:42:43.430 30479 30528 I wgz_demo: pointer down x touch 1,1 buttons 1 wheel 0,0\n" ++
        "12-07 15:42:43.430 30479 30528 I wgz_demo: pointer down 1\n" ++
        "12-07 15:42:43.430 30479 30528 I wgz_demo: pointer down 1 touch y,1\n" ++
        "12-07 15:42:43.430 30479 30528 I wgz_demo: pointer down 1 touch 1,y\n";
    var buf: [4]PointerLine = undefined;
    const got = parsePointers(out, "wgz_demo", &buf);
    try std.testing.expectEqual(@as(usize, 2), got.len);
    try std.testing.expectEqualStrings("enter", got[0].phase);
    try std.testing.expectEqual(@as(u64, 0), got[0].id);
    try std.testing.expectEqualStrings("touch", got[0].kind);
    try std.testing.expectEqual(@as(f32, 300), got[0].x);
    try std.testing.expectEqual(@as(f32, 800), got[0].y);
    try std.testing.expectEqual(@as(u64, 2147483648), got[1].id);
    try std.testing.expectEqual(@as(usize, 1), parsePointers(out, "wgz_demo", buf[0..1]).len);
}

test "pointerScript: phase and id words, each run of one pointer's moves as one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = struct {
        fn of(phase: []const u8, id: u64) PointerLine {
            return .{ .phase = phase, .id = id, .kind = "touch", .x = 0, .y = 0 };
        }
    }.of;
    const lines = [_]PointerLine{ l("enter", 0), l("down", 0), l("move", 0), l("move", 0), l("move", 1), l("move", 0), l("up", 0), l("leave", 0) };
    try std.testing.expectEqualStrings("enter0 down0 move0* move1* move0* up0 leave0", try pointerScript(arena.allocator(), &lines));
    try std.testing.expectEqualStrings("", try pointerScript(arena.allocator(), &.{}));
}

test "keyLines reads the demo's key and focus lines, without auto-repeats" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = "12-07 16:06:51.199 20878 20895 I wgz_demo: focus true\r\n" ++
        "12-07 16:06:53.919 20878 20878 I wgz     : key action 0 keycode 29 scan 0 meta 0x0 repeat 0 char 97\n" ++
        "12-07 16:06:53.923 20878 20895 I wgz_demo: key down a char 97 mods 0 repeat false\n" ++
        "12-07 16:06:53.923 20878 20895 I wgz_demo: key down a char 97 mods 0 repeat true\n" ++
        "12-07 16:06:53.923 20878 20895 I wgz_demo: key down a char 97 mods 0 repeat false extra\n" ++
        "12-07 16:06:53.923 20878 20895 I wgz_demo: key down a nochar 97 mods 0 repeat false\n" ++
        "12-07 16:06:53.923 20878 20895 I wgz_demo: key down a char 97 nomods 0 repeat false\n" ++
        "12-07 16:06:53.923 20878 20895 I wgz_demo: key down a char 97 mods 0 norepeat false\n" ++
        "12-07 16:06:53.923 20878 20895 I wgz_demo: key down\n" ++
        "12-07 16:06:55.219 20878 20895 I wgz_demo: key up digit1 char 33 mods 1 repeat false\n" ++
        "12-07 16:06:58.399 20878 20895 I other: focus false\n";
    const got = try keyLines(arena.allocator(), out, "wgz_demo");
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqualStrings("focus true", got[0]);
    try std.testing.expectEqualStrings("down a 97 0", got[1]);
    try std.testing.expectEqualStrings("up digit1 33 1", got[2]);
}
