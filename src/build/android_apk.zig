//! `android_apk`: makes a signed debug APK from per-ABI native libraries with the Android SDK's build-tools and no Gradle
//! (`androidApk` in `build.zig`, docs/design/android.md, "Build and packaging").
//!
//! usage: android_apk --sdk <root> --jdk <dir> --name <name> --package <package> --min-sdk <n> [--manifest <file>]
//!                    --work <dir> --out <apk> (--lib <abi> <path>)...
//!
//! - The newest `<root>/build-tools/<version>` with `aapt2`, `zipalign` and `lib/apksigner.jar`, and the newest
//!   `<root>/platforms/android-<n>/android.jar`; `<dir>/bin/java` and `keytool` run `apksigner` and make the key.
//! - The manifest is `--manifest` or `manifestXml`'s (a `NativeActivity` loading `lib<name>.so`, no code), linked against the
//!   platform's `android.jar` by `aapt2 link --debug-mode`.
//! - Each library goes in as `lib/<abi>/lib<name>.so`, stored uncompressed so it loads straight from the APK; then
//!   `zipalign -P 16` (16 KB pages, Android 15 devices) and `apksigner` with the debug key `~/.android/debug.keystore`, which is
//!   made with the SDK's usual alias and passwords when missing, so every debug build on the machine signs alike.
//!
//! Fails naming the missing piece: build-tools, a platform, a JDK. Windows tools run from WSL get their paths through `wslpath -w`.
const std = @import("std");
const builtin = @import("builtin");
const zip = std.zip;

const Allocator = std.mem.Allocator;
const Io = std.Io;

/// An Android ABI a library is built for.
pub const Abi = enum {
    x86_64,
    arm64,

    /// The ABI's directory under `lib/` in an APK.
    pub fn dirName(a: Abi) []const u8 {
        return switch (a) {
            .x86_64 => "x86_64",
            .arm64 => "arm64-v8a",
        };
    }
};

/// What the generated manifest says.
pub const ManifestOptions = struct {
    /// The library's name without `lib` and `.so`, also the label.
    name: []const u8,
    package: []const u8,
    min_sdk: u32,
    target_sdk: u32,
};

/// The manifest of an APK with no code whose one activity is `android.app.NativeActivity` loading `lib<name>.so`. It handles
/// its own rotation, resizing and keyboard changes (the window is resized, the activity is not recreated) and needs Vulkan 1.1.
pub fn manifestXml(gpa: Allocator, o: ManifestOptions) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\<?xml version="1.0" encoding="utf-8"?>
        \\<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{[package]s}" android:versionCode="1" android:versionName="1.0">
        \\    <uses-sdk android:minSdkVersion="{[min]d}" android:targetSdkVersion="{[target]d}"/>
        \\    <uses-feature android:name="android.hardware.vulkan.version" android:version="0x401000" android:required="true"/>
        \\    <application android:label="{[name]s}" android:hasCode="false">
        \\        <activity android:name="android.app.NativeActivity" android:exported="true"
        \\                  android:configChanges="orientation|screenSize|smallestScreenSize|screenLayout|keyboard|keyboardHidden|navigation|density|uiMode">
        \\            <meta-data android:name="android.app.lib_name" android:value="{[name]s}"/>
        \\            <intent-filter>
        \\                <action android:name="android.intent.action.MAIN"/>
        \\                <category android:name="android.intent.category.LAUNCHER"/>
        \\            </intent-filter>
        \\        </activity>
        \\    </application>
        \\</manifest>
        \\
    , .{ .package = o.package, .min = o.min_sdk, .target = o.target_sdk, .name = o.name });
}

/// The API level of a platform directory name (`android-36`, `android-37.0`), or null for another name.
pub fn platformApi(dir_name: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, dir_name, "android-")) return null;
    const rest = dir_name["android-".len..];
    const end = std.mem.indexOfScalar(u8, rest, '.') orelse rest.len;
    return std.fmt.parseInt(u32, rest[0..end], 10) catch null;
}

/// Whether build-tools version `a` (`37.0.0`, `35.0.0-rc1`) is older than `b`, comparing the dotted numbers.
pub fn versionLess(a: []const u8, b: []const u8) bool {
    var ia = std.mem.tokenizeAny(u8, a, ".-");
    var ib = std.mem.tokenizeAny(u8, b, ".-");
    while (true) {
        const x = ia.next() orelse return ib.peek() != null;
        const y = ib.next() orelse return false;
        const nx = std.fmt.parseInt(u32, x, 10) catch 0;
        const ny = std.fmt.parseInt(u32, y, 10) catch 0;
        if (nx != ny) return nx < ny;
    }
}

/// A file to add to an APK, stored uncompressed.
pub const Stored = struct { name: []const u8, data: []const u8 };

/// `apk` (a zip, copied entry by entry as it is) with `add` appended as stored entries; `error.BadZip` when `apk` is not a zip
/// without ZIP64 records.
pub fn addStored(gpa: Allocator, apk: []const u8, add: []const Stored) ![]u8 {
    const end_at = std.mem.findLast(u8, apk, &zip.end_record_sig) orelse return error.BadZip;
    const end = readStruct(zip.EndRecord, apk, end_at) orelse return error.BadZip;
    if (end.need_zip64()) return error.BadZip;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var central: std.ArrayList(u8) = .empty;
    defer central.deinit(gpa);

    var at: usize = end.central_directory_offset;
    for (0..end.record_count_total) |_| {
        var cd = readStruct(zip.CentralDirectoryFileHeader, apk, at) orelse return error.BadZip;
        if (!std.mem.eql(u8, &cd.signature, &zip.central_file_header_sig)) return error.BadZip;
        const cd_len = @sizeOf(zip.CentralDirectoryFileHeader) + @as(usize, cd.filename_len) + cd.extra_len + cd.comment_len;
        if (at + cd_len > apk.len) return error.BadZip;
        const lh_at: usize = cd.local_file_header_offset;
        const lh = readStruct(zip.LocalFileHeader, apk, lh_at) orelse return error.BadZip;
        if (!std.mem.eql(u8, &lh.signature, &zip.local_file_header_sig)) return error.BadZip;
        var len = @sizeOf(zip.LocalFileHeader) + @as(usize, lh.filename_len) + lh.extra_len + cd.compressed_size;
        if (@as(u16, @bitCast(cd.flags)) & 0x08 != 0) { // general purpose bit 3
            // Optional signature, CRC-32, compressed and uncompressed sizes.
            len += if (lh_at + len + 4 <= apk.len and std.mem.eql(u8, apk[lh_at + len ..][0..4], "PK\x07\x08")) 16 else 12;
        }
        if (lh_at + len > apk.len) return error.BadZip;
        cd.local_file_header_offset = std.math.cast(u32, out.items.len) orelse return error.BadZip;
        try out.appendSlice(gpa, apk[lh_at..][0..len]);
        try central.appendSlice(gpa, std.mem.asBytes(&cd));
        try central.appendSlice(gpa, apk[at + @sizeOf(zip.CentralDirectoryFileHeader) ..][0 .. cd_len - @sizeOf(zip.CentralDirectoryFileHeader)]);
        at += cd_len;
    }
    for (add) |f| {
        const crc = std.hash.Crc32.hash(f.data);
        const size = std.math.cast(u32, f.data.len) orelse return error.BadZip;
        const name_len = std.math.cast(u16, f.name.len) orelse return error.BadZip;
        const offset = std.math.cast(u32, out.items.len) orelse return error.BadZip;
        // MS-DOS date 1980-01-01, so the APK is the same for the same inputs.
        const lh: zip.LocalFileHeader = .{ .signature = zip.local_file_header_sig, .version_needed_to_extract = 10, .flags = @bitCast(@as(u16, 0)), .compression_method = .store, .last_modification_time = 0, .last_modification_date = 0x21, .crc32 = crc, .compressed_size = size, .uncompressed_size = size, .filename_len = name_len, .extra_len = 0 };
        try out.appendSlice(gpa, std.mem.asBytes(&lh));
        try out.appendSlice(gpa, f.name);
        try out.appendSlice(gpa, f.data);
        const cd: zip.CentralDirectoryFileHeader = .{ .signature = zip.central_file_header_sig, .version_made_by = 10, .version_needed_to_extract = 10, .flags = @bitCast(@as(u16, 0)), .compression_method = .store, .last_modification_time = 0, .last_modification_date = 0x21, .crc32 = crc, .compressed_size = size, .uncompressed_size = size, .filename_len = name_len, .extra_len = 0, .comment_len = 0, .disk_number = 0, .internal_file_attributes = 0, .external_file_attributes = 0, .local_file_header_offset = offset };
        try central.appendSlice(gpa, std.mem.asBytes(&cd));
        try central.appendSlice(gpa, f.name);
    }
    const count = std.math.cast(u16, end.record_count_total + add.len) orelse return error.BadZip;
    const er: zip.EndRecord = .{ .signature = zip.end_record_sig, .disk_number = 0, .central_directory_disk_number = 0, .record_count_disk = count, .record_count_total = count, .central_directory_size = std.math.cast(u32, central.items.len) orelse return error.BadZip, .central_directory_offset = std.math.cast(u32, out.items.len) orelse return error.BadZip, .comment_len = 0 };
    try out.appendSlice(gpa, central.items);
    try out.appendSlice(gpa, std.mem.asBytes(&er));
    return out.toOwnedSlice(gpa);
}

fn readStruct(comptime T: type, bytes: []const u8, at: usize) ?T {
    if (at > bytes.len or bytes.len - at < @sizeOf(T)) return null;
    return std.mem.bytesToValue(T, bytes[at..][0..@sizeOf(T)]);
}

/// What the command line asks for.
const Args = struct {
    sdk: []const u8,
    jdk: []const u8,
    name: []const u8,
    package: []const u8,
    min_sdk: u32,
    manifest: ?[]const u8,
    work: []const u8,
    out: []const u8,
    libs: []const Lib,
};

/// A native library and its ABI.
const Lib = struct { abi: Abi, path: []const u8 };

/// The arguments after the program name, or null when one is missing, unknown or malformed.
fn parseArgs(arena: Allocator, argv: []const []const u8) !?Args {
    var sdk: ?[]const u8 = null;
    var jdk: ?[]const u8 = null;
    var name: ?[]const u8 = null;
    var package: ?[]const u8 = null;
    var min_sdk: ?u32 = null;
    var manifest: ?[]const u8 = null;
    var work: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var libs: std.ArrayList(Lib) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 2) {
        if (i + 1 >= argv.len) return null;
        const flag = argv[i];
        const v = argv[i + 1];
        if (std.mem.eql(u8, flag, "--sdk")) {
            sdk = v;
        } else if (std.mem.eql(u8, flag, "--jdk")) {
            jdk = v;
        } else if (std.mem.eql(u8, flag, "--name")) {
            name = v;
        } else if (std.mem.eql(u8, flag, "--package")) {
            package = v;
        } else if (std.mem.eql(u8, flag, "--min-sdk")) {
            min_sdk = std.fmt.parseInt(u32, v, 10) catch return null;
        } else if (std.mem.eql(u8, flag, "--manifest")) {
            manifest = v;
        } else if (std.mem.eql(u8, flag, "--work")) {
            work = v;
        } else if (std.mem.eql(u8, flag, "--out")) {
            out = v;
        } else if (std.mem.eql(u8, flag, "--lib") and i + 2 < argv.len) {
            try libs.append(arena, .{ .abi = std.meta.stringToEnum(Abi, v) orelse return null, .path = argv[i + 2] });
            i += 1;
        } else return null;
    }
    if (libs.items.len == 0) return null;
    return .{
        .sdk = sdk orelse return null,
        .jdk = jdk orelse return null,
        .name = name orelse return null,
        .package = package orelse return null,
        .min_sdk = min_sdk orelse return null,
        .manifest = manifest,
        .work = work orelse return null,
        .out = out orelse return null,
        .libs = libs.items,
    };
}

/// Prints to stderr and exits 1.
fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("androidApk: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

/// `<dir>/<name>` or `<dir>/<name>.exe`, whichever exists.
fn tool(arena: Allocator, io: Io, dir: []const u8, name: []const u8) !?[]const u8 {
    for ([_][]const u8{ "", ".exe" }) |ext| {
        const p = try std.fmt.allocPrint(arena, "{s}{c}{s}{s}", .{ dir, std.fs.path.sep, name, ext });
        if (exists(io, p)) return p;
    }
    return null;
}

fn exists(io: Io, path: []const u8) bool {
    Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// The newest subdirectory of `dir` (by `less` on the names) for which `ok` holds; null when there is none or `dir` cannot be
/// opened.
fn newest(arena: Allocator, io: Io, dir: []const u8, less: *const fn ([]const u8, []const u8) bool, ok: *const fn (Allocator, Io, []const u8) bool) !?[]const u8 {
    var d = Io.Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch return null;
    defer d.close(io);
    var best: ?[]const u8 = null;
    var it = d.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .directory and e.kind != .sym_link) continue; // `ok` looks inside either
        const full = try std.fs.path.join(arena, &.{ dir, e.name });
        if (!ok(arena, io, full)) continue;
        if (best == null or less(std.fs.path.basename(best.?), e.name)) best = full;
    }
    return best;
}

fn hasBuildTools(arena: Allocator, io: Io, dir: []const u8) bool {
    const aapt2 = tool(arena, io, dir, "aapt2") catch return false;
    const zipalign = tool(arena, io, dir, "zipalign") catch return false;
    const signer = std.fs.path.join(arena, &.{ dir, "lib", "apksigner.jar" }) catch return false;
    return aapt2 != null and zipalign != null and exists(io, signer);
}

fn hasPlatform(arena: Allocator, io: Io, dir: []const u8) bool {
    if (platformApi(std.fs.path.basename(dir)) == null) return false;
    const jar = std.fs.path.join(arena, &.{ dir, "android.jar" }) catch return false;
    return exists(io, jar);
}

fn platformLess(a: []const u8, b: []const u8) bool {
    return platformApi(a).? < platformApi(b).?;
}

/// Runs the SDK's tools. A Windows exe run from WSL reads Windows paths, so its path arguments go through `wslpath -w`.
const Runner = struct {
    arena: Allocator,
    io: Io,

    /// `p` as `exe` reads it.
    fn path(r: Runner, exe: []const u8, p: []const u8) ![]const u8 {
        if (!(builtin.os.tag == .linux and std.mem.endsWith(u8, exe, ".exe"))) return p;
        const w = try std.process.run(r.arena, r.io, .{ .argv = &.{ "wslpath", "-w", p } });
        if (w.term != .exited or w.term.exited != 0) fail("wslpath -w {s}: {s}", .{ p, w.stderr });
        return std.mem.trimEnd(u8, w.stdout, "\r\n");
    }

    /// Runs `argv`, failing with its output unless it exits 0.
    fn run(r: Runner, argv: []const []const u8) !void {
        const res = try std.process.run(r.arena, r.io, .{ .argv = argv });
        if (res.term == .exited and res.term.exited == 0) return;
        fail("{s} failed:\n{s}{s}", .{ try std.mem.join(r.arena, " ", argv), res.stdout, res.stderr });
    }
};

/// The debug keystore the SDK's own tools use: `~/.android/debug.keystore` (`%USERPROFILE%` on Windows).
fn debugKeystore(arena: Allocator, env: *const std.process.Environ.Map) ![]const u8 {
    const home = env.get(if (builtin.os.tag == .windows) "USERPROFILE" else "HOME") orelse fail("no home directory for the debug keystore", .{});
    return std.fs.path.join(arena, &.{ home, ".android", "debug.keystore" });
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    const a = (try parseArgs(arena, argv[1..])) orelse
        fail("usage: android_apk --sdk <root> --jdk <dir> --name <name> --package <package> --min-sdk <n> [--manifest <file>] --work <dir> --out <apk> (--lib <abi> <path>)...", .{});
    const r: Runner = .{ .arena = arena, .io = io };
    const cwd = Io.Dir.cwd();

    const bt_root = try std.fs.path.join(arena, &.{ a.sdk, "build-tools" });
    const bt = (try newest(arena, io, bt_root, versionLess, hasBuildTools)) orelse
        fail("no build-tools in {s} (-Dandroid-sdk; needs aapt2, zipalign and lib/apksigner.jar)", .{bt_root});
    const pf_root = try std.fs.path.join(arena, &.{ a.sdk, "platforms" });
    const pf = (try newest(arena, io, pf_root, platformLess, hasPlatform)) orelse
        fail("no platform in {s} (-Dandroid-sdk; needs android-<n>/android.jar)", .{pf_root});
    const jdk_bin = try std.fs.path.join(arena, &.{ a.jdk, "bin" });
    const java = (try tool(arena, io, jdk_bin, "java")) orelse fail("no JDK at {s} (-Dandroid-jdk; apksigner needs bin/java)", .{a.jdk});
    const keytool = (try tool(arena, io, jdk_bin, "keytool")) orelse fail("no keytool in {s} (-Dandroid-jdk)", .{jdk_bin});
    const aapt2 = (try tool(arena, io, bt, "aapt2")).?;
    const zipalign = (try tool(arena, io, bt, "zipalign")).?;
    const android_jar = try std.fs.path.join(arena, &.{ pf, "android.jar" });
    const apksigner = try std.fs.path.join(arena, &.{ bt, "lib", "apksigner.jar" });

    const manifest = a.manifest orelse blk: {
        const p = try std.fs.path.join(arena, &.{ a.work, "AndroidManifest.xml" });
        const text = try manifestXml(arena, .{ .name = a.name, .package = a.package, .min_sdk = a.min_sdk, .target_sdk = platformApi(std.fs.path.basename(pf)).? });
        try cwd.writeFile(io, .{ .sub_path = p, .data = text });
        break :blk p;
    };

    const linked = try std.fs.path.join(arena, &.{ a.work, "linked.apk" });
    try r.run(&.{ aapt2, "link", "--debug-mode", "-o", try r.path(aapt2, linked), "--manifest", try r.path(aapt2, manifest), "-I", try r.path(aapt2, android_jar) });

    const stored = try arena.alloc(Stored, a.libs.len);
    for (a.libs, stored) |l, *s| s.* = .{
        .name = try std.fmt.allocPrint(arena, "lib/{s}/lib{s}.so", .{ l.abi.dirName(), a.name }),
        .data = try cwd.readFileAlloc(io, l.path, arena, .unlimited),
    };
    const merged = addStored(arena, try cwd.readFileAlloc(io, linked, arena, .unlimited), stored) catch |e| fail("{s}: {t}", .{ linked, e });
    const unaligned = try std.fs.path.join(arena, &.{ a.work, "unaligned.apk" });
    try cwd.writeFile(io, .{ .sub_path = unaligned, .data = merged });

    const aligned = try std.fs.path.join(arena, &.{ a.work, "aligned.apk" });
    try r.run(&.{ zipalign, "-P", "16", "-f", "4", try r.path(zipalign, unaligned), try r.path(zipalign, aligned) });

    const ks = try debugKeystore(arena, init.environ_map);
    if (!exists(io, ks)) {
        if (std.fs.path.dirname(ks)) |d| try cwd.createDirPath(io, d);
        try r.run(&.{ keytool, "-genkeypair", "-keystore", try r.path(keytool, ks), "-storepass", "android", "-alias", "androiddebugkey", "-keypass", "android", "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000", "-dname", "CN=Android Debug,O=Android,C=US" });
    }
    try r.run(&.{ java, "-jar", try r.path(java, apksigner), "sign", "--ks", try r.path(java, ks), "--ks-pass", "pass:android", "--key-pass", "pass:android", "--ks-key-alias", "androiddebugkey", "--out", try r.path(java, a.out), try r.path(java, aligned) });
}

test "manifestXml: a NativeActivity of the library, no code, the SDK levels" {
    const m = try manifestXml(std.testing.allocator, .{ .name = "wgz_demo", .package = "dev.wgz.demo", .min_sdk = 29, .target_sdk = 36 });
    defer std.testing.allocator.free(m);
    for ([_][]const u8{
        "package=\"dev.wgz.demo\"",
        "<uses-sdk android:minSdkVersion=\"29\" android:targetSdkVersion=\"36\"/>",
        "<application android:label=\"wgz_demo\" android:hasCode=\"false\">",
        "<activity android:name=\"android.app.NativeActivity\" android:exported=\"true\"",
        "<meta-data android:name=\"android.app.lib_name\" android:value=\"wgz_demo\"/>",
        "<action android:name=\"android.intent.action.MAIN\"/>",
        "<category android:name=\"android.intent.category.LAUNCHER\"/>",
        "android:name=\"android.hardware.vulkan.version\" android:version=\"0x401000\" android:required=\"true\"",
    }) |want| {
        if (std.mem.indexOf(u8, m, want) == null) {
            std.debug.print("missing: {s}\n", .{want});
            return error.TestExpectedEqual;
        }
    }
    try std.testing.expect(std.mem.startsWith(u8, m, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<manifest "));
    try std.testing.expect(std.mem.endsWith(u8, m, "</manifest>\n"));
}

test "platformApi reads android-<n> and android-<n>.<m>, nothing else" {
    try std.testing.expectEqual(@as(?u32, 36), platformApi("android-36"));
    try std.testing.expectEqual(@as(?u32, 37), platformApi("android-37.0"));
    try std.testing.expectEqual(@as(?u32, null), platformApi("android-TiramisuPrivacySandbox"));
    try std.testing.expectEqual(@as(?u32, null), platformApi("sources"));
}

test "versionLess compares dotted numbers" {
    try std.testing.expect(versionLess("35.0.0", "37.0.0"));
    try std.testing.expect(versionLess("9.0.0", "10.0.0"));
    try std.testing.expect(versionLess("37.0", "37.0.1"));
    try std.testing.expect(!versionLess("37.0.0", "37.0.0"));
    try std.testing.expect(!versionLess("37.0.1", "37.0"));
}

/// A zip of `files`, stored, made by `addStored` from an empty archive.
fn testZip(gpa: Allocator, files: []const Stored) ![]u8 {
    const empty: zip.EndRecord = .{ .signature = zip.end_record_sig, .disk_number = 0, .central_directory_disk_number = 0, .record_count_disk = 0, .record_count_total = 0, .central_directory_size = 0, .central_directory_offset = 0, .comment_len = 0 };
    return addStored(gpa, std.mem.asBytes(&empty), files);
}

test "addStored keeps the entries there are and appends stored ones that extract as given" {
    const gpa = std.testing.allocator;
    const base = try testZip(gpa, &.{ .{ .name = "AndroidManifest.xml", .data = "<manifest/>" }, .{ .name = "resources.arsc", .data = "arsc" } });
    defer gpa.free(base);
    const apk = try addStored(gpa, base, &.{ .{ .name = "lib/x86_64/libwgz_demo.so", .data = "\x7fELF x86_64" }, .{ .name = "lib/arm64-v8a/libwgz_demo.so", .data = "\x7fELF arm64" } });
    defer gpa.free(apk);

    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "app.apk", .data = apk });
    const f = try tmp.dir.openFile(io, "app.apk", .{});
    defer f.close(io);
    var buf: [4096]u8 = undefined;
    var fr = f.reader(io, &buf);
    try tmp.dir.createDirPath(io, "out");
    var out = try tmp.dir.openDir(io, "out", .{});
    defer out.close(io);
    try zip.extract(out, &fr, .{});
    for ([_][2][]const u8{
        .{ "AndroidManifest.xml", "<manifest/>" },
        .{ "resources.arsc", "arsc" },
        .{ "lib/x86_64/libwgz_demo.so", "\x7fELF x86_64" },
        .{ "lib/arm64-v8a/libwgz_demo.so", "\x7fELF arm64" },
    }) |want| {
        const got = try out.readFileAlloc(io, want[0], gpa, .unlimited);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(want[1], got);
    }
}

test "addStored copies an entry followed by a data descriptor whole, and refuses what is not a zip" {
    const gpa = std.testing.allocator;
    const base = try testZip(gpa, &.{.{ .name = "a", .data = "xyz" }});
    defer gpa.free(base);
    // The entry marked as followed by a data descriptor (with its signature), and one inserted after its data.
    const lh_len = @sizeOf(zip.LocalFileHeader) + 1 + 3;
    var with: std.ArrayList(u8) = .empty;
    defer with.deinit(gpa);
    try with.appendSlice(gpa, base[0..lh_len]);
    try with.appendSlice(gpa, "PK\x07\x08" ++ "\x00\x00\x00\x00" ++ "\x00\x00\x00\x00" ++ "\x00\x00\x00\x00");
    try with.appendSlice(gpa, base[lh_len..]);
    const items = with.items;
    items[6] |= 0x08; // local header flags
    const cd_at = lh_len + 16;
    items[cd_at + 8] |= 0x08; // central header flags
    std.mem.writeInt(u32, items[items.len - 6 ..][0..4], @intCast(cd_at), .little); // central directory offset
    const apk = try addStored(gpa, items, &.{.{ .name = "b", .data = "q" }});
    defer gpa.free(apk);
    try std.testing.expectEqualSlices(u8, items[0..cd_at], apk[0..cd_at]);
    try std.testing.expectEqualSlices(u8, &zip.local_file_header_sig, apk[cd_at..][0..4]);

    try std.testing.expectError(error.BadZip, addStored(gpa, "not a zip", &.{}));
    try std.testing.expectError(error.BadZip, addStored(gpa, base[0 .. base.len - 1], &.{}));
}

test "parseArgs: every flag but --manifest is required, and at least one library" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const full = [_][]const u8{ "--sdk", "/sdk", "--jdk", "/jdk", "--name", "demo", "--package", "dev.wgz.demo", "--min-sdk", "29", "--work", "/w", "--out", "/o.apk", "--lib", "x86_64", "/a.so", "--lib", "arm64", "/b.so" };
    const a = (try parseArgs(arena.allocator(), &full)).?;
    try std.testing.expectEqual(@as(u32, 29), a.min_sdk);
    try std.testing.expectEqual(@as(?[]const u8, null), a.manifest);
    try std.testing.expectEqual(@as(usize, 2), a.libs.len);
    try std.testing.expectEqual(Abi.arm64, a.libs[1].abi);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), full[0 .. full.len - 6]));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), full[2..]));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--lib", "mips", "/a.so" }));
}
