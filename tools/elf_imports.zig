//! `elf_imports`: fails when a shared library imports a symbol that none of the libraries it names in `DT_NEEDED` defines, which
//! Android's loader refuses at `dlopen` (`cannot locate symbol`) where a desktop linker would have said so at link time.
//!
//! usage: elf_imports <library> <dir>...
//!
//! Each `DT_NEEDED` name is looked up in the `<dir>`s in order (the NDK's per-API stubs); one found in none is reported. Weak
//! imports may stay unresolved. 64-bit little-endian ELF only (the Android ABIs wgz builds).
const std = @import("std");

const Allocator = std.mem.Allocator;

const sht_dynsym = 11;
const sht_dynamic = 6;
const dt_null = 0;
const dt_needed = 1;
const stb_weak = 2;
const shn_undef = 0;

const Ehdr = extern struct {
    ident: [16]u8,
    type: u16,
    machine: u16,
    version: u32,
    entry: u64,
    phoff: u64,
    shoff: u64,
    flags: u32,
    ehsize: u16,
    phentsize: u16,
    phnum: u16,
    shentsize: u16,
    shnum: u16,
    shstrndx: u16,
};

const Shdr = extern struct {
    name: u32,
    type: u32,
    flags: u64,
    addr: u64,
    offset: u64,
    size: u64,
    link: u32,
    info: u32,
    addralign: u64,
    entsize: u64,
};

const Sym = extern struct {
    name: u32,
    info: u8,
    other: u8,
    shndx: u16,
    value: u64,
    size: u64,
};

const Dyn = extern struct { tag: i64, val: u64 };

/// What a shared library's dynamic section and symbol table say, as slices of its bytes.
pub const Dynamic = struct {
    /// `DT_NEEDED` names, in order.
    needed: []const []const u8,
    /// Undefined, non-weak symbols.
    imports: []const []const u8,
    /// Defined symbols.
    exports: []const []const u8,
};

/// Reads `Dynamic` from the ELF image `bytes`; `error.BadElf` when it is not a 64-bit little-endian ELF with a `.dynsym`.
pub fn parse(arena: Allocator, bytes: []const u8) !Dynamic {
    if (bytes.len < @sizeOf(Ehdr) or !std.mem.eql(u8, bytes[0..4], "\x7fELF") or bytes[4] != 2 or bytes[5] != 1) return error.BadElf;
    const eh = read(Ehdr, bytes, 0) orelse return error.BadElf;
    var needed: std.ArrayList([]const u8) = .empty;
    var imports: std.ArrayList([]const u8) = .empty;
    var exports: std.ArrayList([]const u8) = .empty;
    var saw_dynsym = false;
    for (0..eh.shnum) |i| {
        const sh = read(Shdr, bytes, eh.shoff + i * @sizeOf(Shdr)) orelse return error.BadElf;
        if (sh.type != sht_dynsym and sh.type != sht_dynamic) continue;
        const strtab = read(Shdr, bytes, eh.shoff + @as(u64, sh.link) * @sizeOf(Shdr)) orelse return error.BadElf;
        if (sh.type == sht_dynamic) {
            var off = sh.offset;
            while (off + @sizeOf(Dyn) <= sh.offset + sh.size) : (off += @sizeOf(Dyn)) {
                const d = read(Dyn, bytes, off) orelse return error.BadElf;
                if (d.tag == dt_null) break;
                if (d.tag == dt_needed) try needed.append(arena, try string(bytes, strtab, d.val));
            }
            continue;
        }
        saw_dynsym = true;
        var off = sh.offset + @sizeOf(Sym); // entry 0 is the null symbol
        while (off + @sizeOf(Sym) <= sh.offset + sh.size) : (off += @sizeOf(Sym)) {
            const s = read(Sym, bytes, off) orelse return error.BadElf;
            const name = try string(bytes, strtab, s.name);
            if (name.len == 0) continue;
            if (s.shndx != shn_undef) {
                try exports.append(arena, name);
            } else if (s.info >> 4 != stb_weak) {
                try imports.append(arena, name);
            }
        }
    }
    if (!saw_dynsym) return error.BadElf;
    return .{ .needed = needed.items, .imports = imports.items, .exports = exports.items };
}

fn read(comptime T: type, bytes: []const u8, off: u64) ?T {
    if (off > bytes.len or bytes.len - off < @sizeOf(T)) return null;
    var v: T = undefined;
    @memcpy(std.mem.asBytes(&v), bytes[@intCast(off)..][0..@sizeOf(T)]);
    return v;
}

fn string(bytes: []const u8, strtab: Shdr, at: u64) ![]const u8 {
    if (at >= strtab.size or strtab.offset + strtab.size > bytes.len) return error.BadElf;
    const s = bytes[@intCast(strtab.offset + at)..@intCast(strtab.offset + strtab.size)];
    const end = std.mem.indexOfScalar(u8, s, 0) orelse return error.BadElf;
    return s[0..end];
}

/// The imports of `lib` that no library in `deps` (its `DT_NEEDED` libraries, parsed) exports.
pub fn unresolved(arena: Allocator, lib: Dynamic, deps: []const Dynamic) ![]const []const u8 {
    var have: std.StringHashMapUnmanaged(void) = .empty;
    for (deps) |d| for (d.exports) |e| try have.put(arena, e, {});
    var missing: std.ArrayList([]const u8) = .empty;
    for (lib.imports) |i| if (!have.contains(i)) try missing.append(arena, i);
    return missing.items;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    if (argv.len < 3) fatal("usage: elf_imports <library> <dir>...", .{});
    const cwd = std.Io.Dir.cwd();
    const lib = parse(arena, try cwd.readFileAlloc(io, argv[1], arena, .unlimited)) catch |e| fatal("{s}: {t}", .{ argv[1], e });
    var deps: std.ArrayList(Dynamic) = .empty;
    for (lib.needed) |name| {
        const found = for (argv[2..]) |dir| {
            const path = try std.fs.path.join(arena, &.{ dir, name });
            const bytes = cwd.readFileAlloc(io, path, arena, .unlimited) catch continue;
            break parse(arena, bytes) catch |e| fatal("{s}: {t}", .{ path, e });
        } else fatal("{s}: DT_NEEDED {s} is in none of the library directories", .{ argv[1], name });
        try deps.append(arena, found);
    }
    const missing = try unresolved(arena, lib, deps.items);
    if (missing.len == 0) return;
    std.debug.print("{s}: {d} imports no DT_NEEDED library defines (Android refuses to load it):", .{ argv[1], missing.len });
    for (missing) |m| std.debug.print(" {s}", .{m});
    std.debug.print("\n", .{});
    std.process.exit(1);
}

fn fatal(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("elf_imports: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

/// A minimal ELF image for the tests: section 0 null, 1 `.dynstr`, 2 `.dynsym`, 3 `.dynamic`.
const TestSym = struct { name: []const u8, defined: bool, weak: bool = false };

fn testElf(arena: Allocator, needed: []const []const u8, syms: []const TestSym) ![]u8 {
    var strs: std.ArrayList(u8) = .empty;
    try strs.append(arena, 0);
    const name_at = try arena.alloc(u32, needed.len + syms.len);
    for (needed, 0..) |n, i| {
        name_at[i] = @intCast(strs.items.len);
        try strs.appendSlice(arena, n);
        try strs.append(arena, 0);
    }
    for (syms, needed.len..) |s, i| {
        name_at[i] = @intCast(strs.items.len);
        try strs.appendSlice(arena, s.name);
        try strs.append(arena, 0);
    }
    var symtab: std.ArrayList(u8) = .empty;
    try symtab.appendSlice(arena, std.mem.asBytes(&std.mem.zeroes(Sym)));
    for (syms, needed.len..) |s, i| {
        const sym: Sym = .{ .name = name_at[i], .info = (@as(u8, if (s.weak) stb_weak else 1) << 4) | 2, .other = 0, .shndx = if (s.defined) 5 else shn_undef, .value = 0, .size = 0 };
        try symtab.appendSlice(arena, std.mem.asBytes(&sym));
    }
    var dyn: std.ArrayList(u8) = .empty;
    for (needed, 0..) |_, i| try dyn.appendSlice(arena, std.mem.asBytes(&Dyn{ .tag = dt_needed, .val = name_at[i] }));
    try dyn.appendSlice(arena, std.mem.asBytes(&Dyn{ .tag = dt_null, .val = 0 }));

    const str_off = @sizeOf(Ehdr);
    const sym_off = str_off + strs.items.len;
    const dyn_off = sym_off + symtab.items.len;
    const sh_off = dyn_off + dyn.items.len;
    var out: std.ArrayList(u8) = .empty;
    var ident: [16]u8 = @splat(0);
    @memcpy(ident[0..6], "\x7fELF\x02\x01");
    try out.appendSlice(arena, std.mem.asBytes(&Ehdr{ .ident = ident, .type = 3, .machine = 183, .version = 1, .entry = 0, .phoff = 0, .shoff = sh_off, .flags = 0, .ehsize = @sizeOf(Ehdr), .phentsize = 0, .phnum = 0, .shentsize = @sizeOf(Shdr), .shnum = 4, .shstrndx = 0 }));
    try out.appendSlice(arena, strs.items);
    try out.appendSlice(arena, symtab.items);
    try out.appendSlice(arena, dyn.items);
    const z = std.mem.zeroes(Shdr);
    var str_sh = z;
    str_sh.type = 3;
    str_sh.offset = str_off;
    str_sh.size = strs.items.len;
    var sym_sh = z;
    sym_sh.type = sht_dynsym;
    sym_sh.offset = sym_off;
    sym_sh.size = symtab.items.len;
    sym_sh.link = 1;
    var dyn_sh = z;
    dyn_sh.type = sht_dynamic;
    dyn_sh.offset = dyn_off;
    dyn_sh.size = dyn.items.len;
    dyn_sh.link = 1;
    for ([_]Shdr{ z, str_sh, sym_sh, dyn_sh }) |sh| try out.appendSlice(arena, std.mem.asBytes(&sh));
    return out.items;
}

test "parse reads DT_NEEDED, the non-weak imports and the exports" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse(a, try testElf(a, &.{ "libdl.so", "liblog.so" }, &.{
        .{ .name = "ANativeWindow_acquire", .defined = false },
        .{ .name = "__cxa_finalize", .defined = false, .weak = true },
        .{ .name = "wgpuCreateInstance", .defined = true },
    }));
    try std.testing.expectEqual(@as(usize, 2), d.needed.len);
    try std.testing.expectEqualStrings("liblog.so", d.needed[1]);
    try std.testing.expectEqual(@as(usize, 1), d.imports.len);
    try std.testing.expectEqualStrings("ANativeWindow_acquire", d.imports[0]);
    try std.testing.expectEqual(@as(usize, 1), d.exports.len);
    try std.testing.expectEqualStrings("wgpuCreateInstance", d.exports[0]);
}

test "parse refuses what is not a 64-bit little-endian ELF with a dynamic symbol table, or runs off its end" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.BadElf, parse(a, "\x7fELF"));
    const good = try testElf(a, &.{}, &.{.{ .name = "x", .defined = true }});
    const big_endian = try a.dupe(u8, good);
    big_endian[5] = 2;
    try std.testing.expectError(error.BadElf, parse(a, big_endian));
    try std.testing.expectError(error.BadElf, parse(a, good[0 .. good.len - 1]));
    const no_dynsym = try a.dupe(u8, good);
    std.mem.writeInt(u16, no_dynsym[60..62], 2, .little); // shnum: the null section and .dynstr only
    try std.testing.expectError(error.BadElf, parse(a, no_dynsym));
}

test "unresolved names the imports no needed library exports" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lib = try parse(a, try testElf(a, &.{ "libdl.so", "liblog.so" }, &.{
        .{ .name = "dlopen", .defined = false },
        .{ .name = "__android_log_write", .defined = false },
        .{ .name = "ANativeWindow_acquire", .defined = false },
    }));
    const dl = try parse(a, try testElf(a, &.{}, &.{.{ .name = "dlopen", .defined = true }}));
    const log = try parse(a, try testElf(a, &.{}, &.{.{ .name = "__android_log_write", .defined = true }}));
    const android = try parse(a, try testElf(a, &.{}, &.{.{ .name = "ANativeWindow_acquire", .defined = true }}));
    const missing = try unresolved(a, lib, &.{ dl, log });
    try std.testing.expectEqual(@as(usize, 1), missing.len);
    try std.testing.expectEqualStrings("ANativeWindow_acquire", missing[0]);
    try std.testing.expectEqual(@as(usize, 0), (try unresolved(a, lib, &.{ dl, log, android })).len);
}
