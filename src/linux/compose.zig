//! Compose sequences and dead keys, read from the locale's Compose file the way xkbcommon-compose does: the file is found
//! (`XCOMPOSEFILE`, `~/.XCompose`, the locale's file under `/usr/share/X11/locale`), parsed into a trie of keysym sequences,
//! and fed one keysym at a time. Backend-neutral and free of file access: the caller gives `Source`, which reads a file by path,
//! so the parser and the search are tested on bytes. Without a Compose file there is no table, and a dead key types nothing.
const std = @import("std");
const Allocator = std.mem.Allocator;
const keysym = @import("keysym.zig");

/// Longest sequence of keysyms a line may have (xkbcommon's limit).
pub const max_sequence = 10;
/// Deepest `include` chain followed.
const max_include_depth = 5;
const none: u32 = std.math.maxInt(u32);

/// Reads a whole file, or returns null when it cannot be read. The result is owned by the caller (`alloc`).
pub const Source = struct {
    ctx: ?*anyopaque = null,
    read: *const fn (ctx: ?*anyopaque, alloc: Allocator, path: []const u8) ?[]u8,
};

/// What the file search reads from the environment; an empty value counts as unset, as everywhere in wgz.
pub const Env = struct {
    xcomposefile: ?[]const u8 = null,
    home: ?[]const u8 = null,
    lc_all: ?[]const u8 = null,
    lc_ctype: ?[]const u8 = null,
    lang: ?[]const u8 = null,
    /// Where `compose.dir`, `locale.alias` and the locale directories live.
    system_dir: []const u8 = "/usr/share/X11/locale",
};

const Node = struct {
    sym: u32,
    first_child: u32 = none,
    next_sibling: u32 = none,
    /// Where this node's result starts in `Table.results`, `none` when no sequence ends here.
    result_start: u32 = none,
    result_len: u32 = 0,
};

/// Where a sequence stands after a keysym.
pub const Status = enum {
    /// The keysym is no part of a sequence (or is a modifier): it types as itself.
    nothing,
    /// A sequence is in progress: the keysym is consumed.
    composing,
    /// A sequence is complete: `Table.result` has what it types.
    composed,
    /// A sequence was in progress and this keysym does not continue it: both are consumed.
    cancelled,
};

/// The position in a sequence; the start is the root.
pub const State = struct { node: u32 = 0 };

/// The sequences of a Compose file.
pub const Table = struct {
    nodes: std.ArrayList(Node) = .empty,
    results: std.ArrayList(u21) = .empty,
    /// Lines the parser could not use (an unknown keysym, a modifier, a malformed line).
    skipped: usize = 0,
    /// Sequences stored (a later one with the same keysyms replaces the earlier and counts again).
    entries: usize = 0,

    /// An empty table: every keysym is `nothing`.
    pub fn init(alloc: Allocator) Allocator.Error!Table {
        var t: Table = .{};
        try t.nodes.append(alloc, .{ .sym = 0 });
        return t;
    }

    /// Frees the table.
    pub fn deinit(self: *Table, alloc: Allocator) void {
        self.nodes.deinit(alloc);
        self.results.deinit(alloc);
    }

    fn child(self: *const Table, parent: u32, sym: u32) u32 {
        var c = self.nodes.items[parent].first_child;
        while (c != none and self.nodes.items[c].sym != sym) c = self.nodes.items[c].next_sibling;
        return c;
    }

    /// Stores `seq` typing `text`. A sequence that continues one already stored replaces it, and one that an existing sequence
    /// continues replaces those, as xkbcommon does: a node is a result or a prefix, never both.
    fn add(self: *Table, alloc: Allocator, seq: []const u32, text: []const u21) Allocator.Error!void {
        var at: u32 = 0;
        for (seq) |sym| {
            self.nodes.items[at].result_start = none; // passing through: it is a prefix now
            var c = self.child(at, sym);
            if (c == none) {
                c = @intCast(self.nodes.items.len);
                try self.nodes.append(alloc, .{ .sym = sym, .next_sibling = self.nodes.items[at].first_child });
                self.nodes.items[at].first_child = c;
            }
            at = c;
        }
        const n = &self.nodes.items[at];
        n.first_child = none; // a sequence that is the prefix of others replaces them
        n.result_start = @intCast(self.results.items.len);
        n.result_len = @intCast(text.len);
        try self.results.appendSlice(alloc, text);
        self.entries += 1;
    }

    /// Feeds one keysym (of a key press, after the layout and modifiers have resolved it) and says what it did.
    pub fn feed(self: *const Table, state: *State, sym: u32) Status {
        if (keysym.isModifier(sym)) return .nothing;
        if (self.nodes.items[state.node].result_start != none) state.node = 0; // the last sequence is done
        const c = self.child(state.node, sym);
        if (c == none) {
            const was_composing = state.node != 0;
            state.node = 0;
            return if (was_composing) .cancelled else .nothing;
        }
        state.node = c;
        return if (self.nodes.items[c].result_start != none) .composed else .composing;
    }

    /// What the sequence that `feed` last reported `composed` types: zero or more codepoints.
    pub fn result(self: *const Table, state: State) []const u21 {
        const n = self.nodes.items[state.node];
        if (n.result_start == none) return &.{};
        return self.results.items[n.result_start..][0..n.result_len];
    }

    /// Parses Compose file text into this table. `vars` expands the `include` forms; `src` reads the included files.
    pub fn parse(self: *Table, alloc: Allocator, text: []const u8, vars: Vars, src: Source) Allocator.Error!void {
        try self.parseDepth(alloc, text, vars, src, 0);
    }

    fn parseDepth(self: *Table, alloc: Allocator, text: []const u8, vars: Vars, src: Source, depth: usize) Allocator.Error!void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            if (std.mem.startsWith(u8, line, "include") and line.len > 7 and (line[7] == ' ' or line[7] == '\t')) {
                try self.include(alloc, line[7..], vars, src, depth);
                continue;
            }
            const parsed = parseLine(line) orelse {
                self.skipped += 1;
                continue;
            };
            try self.add(alloc, parsed.seq[0..parsed.seq_len], parsed.text[0..parsed.text_len]);
        }
    }

    fn include(self: *Table, alloc: Allocator, rest: []const u8, vars: Vars, src: Source, depth: usize) Allocator.Error!void {
        const arg = std.mem.trim(u8, rest, " \t");
        if (depth >= max_include_depth or arg.len < 2 or arg[0] != '"') return;
        const close = std.mem.indexOfScalarPos(u8, arg, 1, '"') orelse return;
        const path = (try vars.expand(alloc, arg[1..close])) orelse return;
        defer alloc.free(path);
        const file = src.read(src.ctx, alloc, path) orelse return;
        defer alloc.free(file);
        try self.parseDepth(alloc, file, vars, src, depth + 1);
    }
};

/// What an `include` line's `%` forms expand to.
pub const Vars = struct {
    /// `%H`: the home directory.
    home: ?[]const u8 = null,
    /// `%L`: the locale's Compose file.
    locale_file: ?[]const u8 = null,
    /// `%S`: the system locale directory.
    system_dir: []const u8 = "/usr/share/X11/locale",

    /// `path` with its leading `%H`, `%L` or `%S` replaced; null when the form's value is not known. The result is owned by the caller.
    fn expand(self: Vars, alloc: Allocator, path: []const u8) Allocator.Error!?[]u8 {
        if (path.len >= 2 and path[0] == '%') {
            const value: ?[]const u8 = switch (path[1]) {
                'H' => self.home,
                'L' => self.locale_file,
                'S' => self.system_dir,
                else => null,
            };
            const v = value orelse return null;
            return try std.mem.concat(alloc, u8, &.{ v, path[2..] });
        }
        return try alloc.dupe(u8, path);
    }
};

const Parsed = struct {
    seq: [max_sequence]u32 = undefined,
    seq_len: usize = 0,
    text: [64]u21 = undefined,
    text_len: usize = 0,
};

/// Parses `<key> <key> : "text" keysym`; null for a line that is not one, names an unknown keysym, has a modifier, a sequence of
/// no or too many keysyms, or has no result.
fn parseLine(line: []const u8) ?Parsed {
    var p: Parsed = .{};
    var i: usize = 0;
    while (true) {
        while (i < line.len and (line[i] == ' ' or line[i] == '\t')) i += 1;
        if (i >= line.len) return null; // no colon
        if (line[i] == ':') break;
        if (line[i] != '<') return null; // a modifier (`Shift <a>`, `!Ctrl`, `~Lock`) or junk
        const close = std.mem.indexOfScalarPos(u8, line, i, '>') orelse return null;
        const sym = keysym.fromName(line[i + 1 .. close]) orelse return null;
        if (p.seq_len == max_sequence) return null;
        p.seq[p.seq_len] = sym;
        p.seq_len += 1;
        i = close + 1;
    }
    if (p.seq_len == 0) return null;
    i += 1;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) i += 1;
    var have = false;
    if (i < line.len and line[i] == '"') {
        i = parseString(line, i, &p) orelse return null;
        have = true;
    }
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) i += 1;
    var end = i;
    while (end < line.len and line[end] != ' ' and line[end] != '\t' and line[end] != '#') end += 1;
    if (end > i) { // a keysym: the result when there is no string
        const sym = keysym.fromName(line[i..end]) orelse return null;
        if (!have) {
            const cp = keysym.toCodepoint(sym);
            if (cp != 0) {
                p.text[0] = cp;
                p.text_len = 1;
            }
            have = true;
        }
    }
    return if (have) p else null;
}

/// Reads the string at `line[start]` (a `"`) into `p.text` as codepoints; returns the index after the closing quote, or null
/// for an unclosed string, one that is not UTF-8 or one that is too long.
fn parseString(line: []const u8, start: usize, p: *Parsed) ?usize {
    var bytes: [256]u8 = undefined;
    var n: usize = 0;
    var i = start + 1;
    while (true) : (i += 1) {
        if (i >= line.len) return null;
        var c = line[i];
        if (c == '"') break;
        if (c == '\\') {
            i += 1;
            if (i >= line.len) return null;
            c = line[i];
            switch (c) {
                '0'...'7' => {
                    var v: u32 = 0;
                    var digits: usize = 0;
                    while (digits < 3 and i < line.len and line[i] >= '0' and line[i] <= '7') : (digits += 1) {
                        v = v * 8 + (line[i] - '0');
                        i += 1;
                    }
                    i -= 1;
                    c = @truncate(v);
                },
                'x', 'X' => {
                    var v: u32 = 0;
                    var digits: usize = 0;
                    while (digits < 2 and i + 1 < line.len and std.ascii.isHex(line[i + 1])) : (digits += 1) {
                        i += 1;
                        v = v * 16 + (std.fmt.charToDigit(line[i], 16) catch unreachable);
                    }
                    c = @truncate(v);
                },
                else => {}, // `\"`, `\\` and anything else stand for the character itself
            }
        }
        if (n == bytes.len) return null;
        bytes[n] = c;
        n += 1;
    }
    if (!std.unicode.utf8ValidateSlice(bytes[0..n])) return null;
    var view = std.unicode.Utf8View.initUnchecked(bytes[0..n]);
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (p.text_len == p.text.len) return null;
        p.text[p.text_len] = cp;
        p.text_len += 1;
    }
    return i + 1;
}

// ---------------------------------------------------------------- finding the file

/// The locale name the environment gives: `LC_ALL`, else `LC_CTYPE`, else `LANG`, else `C`.
pub fn localeName(env: Env) []const u8 {
    for ([_]?[]const u8{ env.lc_all, env.lc_ctype, env.lang }) |v| if (v) |s| if (s.len > 0) return s;
    return "C";
}

/// `en_US.utf8` is `en_US.UTF-8` to the locale files; other codesets are left as written.
fn normaliseCodeset(alloc: Allocator, name: []const u8) Allocator.Error![]u8 {
    const dot = std.mem.indexOfScalar(u8, name, '.') orelse return alloc.dupe(u8, name);
    const end = std.mem.indexOfScalarPos(u8, name, dot, '@') orelse name.len;
    const codeset = name[dot + 1 .. end];
    if (std.ascii.eqlIgnoreCase(codeset, "utf8") or std.ascii.eqlIgnoreCase(codeset, "utf-8")) {
        return std.mem.concat(alloc, u8, &.{ name[0 .. dot + 1], "UTF-8", name[end..] });
    }
    return alloc.dupe(u8, name);
}

/// `dir` and `name` as a POSIX path (Compose files are found through POSIX paths on every host).
fn joinPath(alloc: Allocator, dir: []const u8, name: []const u8) Allocator.Error![]u8 {
    return std.mem.concat(alloc, u8, &.{ std.mem.trimEnd(u8, dir, "/"), "/", name });
}

/// The path `compose.dir` gives for locale `name`, relative to the system directory, or null. A line is `<path>[:] <locale>`.
fn composeDirLookup(alloc: Allocator, dir_text: []const u8, name: []const u8) Allocator.Error!?[]u8 {
    var lines = std.mem.splitScalar(u8, dir_text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var it = std.mem.tokenizeAny(u8, line, " \t");
        const file = std.mem.trimEnd(u8, it.next() orelse continue, ":");
        const locale = it.next() orelse continue;
        if (std.ascii.eqlIgnoreCase(locale, name)) return try alloc.dupe(u8, file);
    }
    return null;
}

/// What `locale.alias` makes of `name`: its line is `<alias> <locale>` (a colon after the alias is allowed).
fn aliasLookup(alloc: Allocator, alias_text: []const u8, name: []const u8) Allocator.Error!?[]u8 {
    var lines = std.mem.splitScalar(u8, alias_text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var it = std.mem.tokenizeAny(u8, line, " \t");
        const alias = std.mem.trimEnd(u8, it.next() orelse continue, ":");
        const real = it.next() orelse continue;
        if (std.ascii.eqlIgnoreCase(alias, name)) return try alloc.dupe(u8, real);
    }
    return null;
}

/// The path of the locale's Compose file under `env.system_dir`, through `compose.dir` and, when the name is not listed there,
/// `locale.alias`; null when neither leads to a file. Owned by the caller.
pub fn localeComposePath(alloc: Allocator, env: Env, src: Source) Allocator.Error!?[]u8 {
    const dir_path = try joinPath(alloc, env.system_dir, "compose.dir");
    defer alloc.free(dir_path);
    const dir_text = src.read(src.ctx, alloc, dir_path) orelse return null;
    defer alloc.free(dir_text);
    const name = try normaliseCodeset(alloc, localeName(env));
    defer alloc.free(name);
    var rel = try composeDirLookup(alloc, dir_text, name);
    if (rel == null) {
        const alias_path = try joinPath(alloc, env.system_dir, "locale.alias");
        defer alloc.free(alias_path);
        if (src.read(src.ctx, alloc, alias_path)) |alias_text| {
            defer alloc.free(alias_text);
            if (try aliasLookup(alloc, alias_text, name)) |real| {
                defer alloc.free(real);
                const real_name = try normaliseCodeset(alloc, real);
                defer alloc.free(real_name);
                rel = try composeDirLookup(alloc, dir_text, real_name);
            }
        }
    }
    const r = rel orelse return null;
    defer alloc.free(r);
    return try joinPath(alloc, env.system_dir, r);
}

/// Finds and parses the Compose file: `XCOMPOSEFILE`, else `~/.XCompose`, else the locale's file, the first that can be read.
/// Null when there is none: then there are no Compose sequences and dead keys type nothing.
pub fn load(alloc: Allocator, env: Env, src: Source) Allocator.Error!?Table {
    const locale_file = try localeComposePath(alloc, env, src);
    defer if (locale_file) |p| alloc.free(p);
    var home_file: ?[]u8 = null;
    defer if (home_file) |p| alloc.free(p);
    if (env.home) |h| if (h.len > 0) {
        home_file = try joinPath(alloc, h, ".XCompose");
    };
    const candidates = [_]?[]const u8{
        if (env.xcomposefile) |p| (if (p.len > 0) p else null) else null,
        home_file,
        locale_file,
    };
    for (candidates) |c| {
        const path = c orelse continue;
        const text = src.read(src.ctx, alloc, path) orelse continue;
        defer alloc.free(text);
        var table = try Table.init(alloc);
        errdefer table.deinit(alloc);
        try table.parse(alloc, text, .{ .home = env.home, .locale_file = locale_file, .system_dir = env.system_dir }, src);
        return table;
    }
    return null;
}

// ---------------------------------------------------------------- tests

const T = std.testing;

/// A fake file system: paths to contents.
const Files = struct {
    map: std.StringHashMapUnmanaged([]const u8) = .empty,
    reads: usize = 0,

    fn put(self: *Files, path: []const u8, content: []const u8) !void {
        try self.map.put(T.allocator, path, content);
    }

    fn deinit(self: *Files) void {
        self.map.deinit(T.allocator);
    }

    fn source(self: *Files) Source {
        return .{ .ctx = self, .read = read };
    }

    fn read(ctx: ?*anyopaque, alloc: Allocator, path: []const u8) ?[]u8 {
        const self: *Files = @ptrCast(@alignCast(ctx.?));
        self.reads += 1;
        const c = self.map.get(path) orelse return null;
        return alloc.dupe(u8, c) catch null;
    }
};

fn parseText(text: []const u8, files: *Files) !Table {
    var t = try Table.init(T.allocator);
    try t.parse(T.allocator, text, .{ .home = "/home/u", .locale_file = "/sys/en/Compose" }, files.source());
    return t;
}

/// Feeds `syms` from the start; returns the last status.
fn run(t: *const Table, syms: []const u32) Status {
    var st: State = .{};
    var last: Status = .nothing;
    for (syms) |s| last = t.feed(&st, s);
    return last;
}

fn typed(t: *const Table, syms: []const u32) []const u21 {
    var st: State = .{};
    for (syms) |s| _ = t.feed(&st, s);
    return t.result(st);
}

const dead_acute = 0xfe51;
const dead_grave = 0xfe50;

test "an empty table passes every key" {
    var t = try Table.init(T.allocator);
    defer t.deinit(T.allocator);
    try T.expectEqual(Status.nothing, run(&t, &.{'a'}));
    try T.expectEqual(Status.nothing, run(&t, &.{dead_acute}));
    var st: State = .{};
    try T.expectEqual(@as(usize, 0), t.result(st).len);
    _ = t.feed(&st, 'a');
}

test "a sequence composes, with its string or its keysym's character" {
    var files: Files = .{};
    defer files.deinit();
    var t = try parseText(
        \\# a comment
        \\
        \\<dead_acute> <e> : "é" eacute # LATIN SMALL LETTER E WITH ACUTE
        \\<Multi_key> <apostrophe> <a> : "á"
        \\<Multi_key> <e> <e> : eacute
        \\<Multi_key> <E> <E> : "É" ccedilla
        \\<dead_grave> <space> : "`" grave
        \\<Multi_key> <U2284> : "x"
        \\
    , &files);
    defer t.deinit(T.allocator);
    try T.expectEqual(@as(usize, 0), t.skipped);
    try T.expectEqual(Status.composing, run(&t, &.{dead_acute}));
    try T.expectEqual(Status.composed, run(&t, &.{ dead_acute, 'e' }));
    try T.expectEqualSlices(u21, &.{0xE9}, typed(&t, &.{ dead_acute, 'e' }));
    try T.expectEqualSlices(u21, &.{0xE1}, typed(&t, &.{ keysym.multi_key, '\'', 'a' }));
    try T.expectEqualSlices(u21, &.{0xE9}, typed(&t, &.{ keysym.multi_key, 'e', 'e' })); // keysym only
    try T.expectEqualSlices(u21, &.{0xC9}, typed(&t, &.{ keysym.multi_key, 'E', 'E' })); // the string wins
    try T.expectEqualSlices(u21, &.{'`'}, typed(&t, &.{ dead_grave, ' ' }));
    try T.expectEqualSlices(u21, &.{'x'}, typed(&t, &.{ keysym.multi_key, 0x01002284 }));
}

test "a key outside any sequence is nothing, one that breaks a sequence cancels it, and a finished one starts over" {
    var files: Files = .{};
    defer files.deinit();
    var t = try parseText("<dead_acute> <e> : \"é\"\n<dead_acute> <a> : \"á\"\n", &files);
    defer t.deinit(T.allocator);
    var st: State = .{};
    try T.expectEqual(Status.nothing, t.feed(&st, 'x'));
    try T.expectEqual(Status.composing, t.feed(&st, dead_acute));
    try T.expectEqual(Status.cancelled, t.feed(&st, 'x')); // consumed with the dead key
    try T.expectEqual(Status.nothing, t.feed(&st, 'x')); // and then typing is plain
    try T.expectEqual(Status.composing, t.feed(&st, dead_acute));
    try T.expectEqual(Status.composed, t.feed(&st, 'e'));
    try T.expectEqual(Status.composing, t.feed(&st, dead_acute)); // the next sequence starts at the root
    try T.expectEqual(Status.composed, t.feed(&st, 'a'));
    try T.expectEqualSlices(u21, &.{0xE1}, t.result(st));
    try T.expectEqual(Status.nothing, t.feed(&st, 'q'));
    try T.expectEqual(@as(usize, 0), t.result(st).len); // a state that is not at a result has none
}

test "modifier keys do not disturb a sequence" {
    var files: Files = .{};
    defer files.deinit();
    var t = try parseText("<dead_acute> <E> : \"É\"\n", &files);
    defer t.deinit(T.allocator);
    var st: State = .{};
    try T.expectEqual(Status.composing, t.feed(&st, dead_acute));
    try T.expectEqual(Status.nothing, t.feed(&st, 0xffe1)); // Shift_L
    try T.expectEqual(Status.nothing, t.feed(&st, 0xff7f)); // Num_Lock
    try T.expectEqual(Status.composed, t.feed(&st, 'E'));
}

test "a later sequence replaces an earlier one, and a prefix and its continuation replace each other" {
    var files: Files = .{};
    defer files.deinit();
    var t = try parseText(
        \\<dead_acute> <e> : "1"
        \\<dead_acute> <e> : "2"
        \\<dead_grave> <a> : "3"
        \\<dead_grave> <a> <b> : "4"
        \\<Multi_key> <c> <d> : "5"
        \\<Multi_key> <c> : "6"
        \\
    , &files);
    defer t.deinit(T.allocator);
    try T.expectEqualSlices(u21, &.{'2'}, typed(&t, &.{ dead_acute, 'e' }));
    try T.expectEqual(Status.composing, run(&t, &.{ dead_grave, 'a' })); // `a` now continues
    try T.expectEqualSlices(u21, &.{'4'}, typed(&t, &.{ dead_grave, 'a', 'b' }));
    try T.expectEqual(Status.composed, run(&t, &.{ keysym.multi_key, 'c' })); // the shorter one replaced `c d`
    try T.expectEqualSlices(u21, &.{'6'}, typed(&t, &.{ keysym.multi_key, 'c' }));
    try T.expectEqual(Status.cancelled, run(&t, &.{ keysym.multi_key, 'z' }));
}

test "strings: escapes, several codepoints, the empty string" {
    var files: Files = .{};
    defer files.deinit();
    var t = try parseText(
        \\<Multi_key> <1> : "\""
        \\<Multi_key> <2> : "\\"
        \\<Multi_key> <3> : "\101\x42\X43"
        \\<Multi_key> <4> : "\303\251"
        \\<Multi_key> <5> : "ab"
        \\<Multi_key> <6> : ""
        \\<Multi_key> <7> : "\q"
        \\<Multi_key> <8> : "x\7y" # bell
        \\
    , &files);
    defer t.deinit(T.allocator);
    try T.expectEqual(@as(usize, 0), t.skipped);
    try T.expectEqualSlices(u21, &.{'"'}, typed(&t, &.{ keysym.multi_key, '1' }));
    try T.expectEqualSlices(u21, &.{'\\'}, typed(&t, &.{ keysym.multi_key, '2' }));
    try T.expectEqualSlices(u21, &.{ 'A', 'B', 'C' }, typed(&t, &.{ keysym.multi_key, '3' }));
    try T.expectEqualSlices(u21, &.{0xE9}, typed(&t, &.{ keysym.multi_key, '4' }));
    try T.expectEqualSlices(u21, &.{ 'a', 'b' }, typed(&t, &.{ keysym.multi_key, '5' }));
    try T.expectEqual(Status.composed, run(&t, &.{ keysym.multi_key, '6' })); // an empty result still completes
    try T.expectEqual(@as(usize, 0), typed(&t, &.{ keysym.multi_key, '6' }).len);
    try T.expectEqualSlices(u21, &.{'q'}, typed(&t, &.{ keysym.multi_key, '7' }));
    try T.expectEqualSlices(u21, &.{ 'x', 7, 'y' }, typed(&t, &.{ keysym.multi_key, '8' }));
}

test "lines that cannot be used are skipped and counted, the rest still load" {
    var files: Files = .{};
    defer files.deinit();
    const long = "<a> <a> <a> <a> <a> <a> <a> <a> <a> <a> <a> : \"x\"\n";
    const text = long ++
        \\<NoSuchKeysym> <a> : "x"
        \\Shift <a> : "x"
        \\<a> <b> "x"
        \\<a> <b
        \\: "x"
        \\<a> <c> : "unclosed
        \\<a> <d> : "\303"
        \\<a> <e> :
        \\<a> <f> : NoSuchKeysym
        \\<a> <g> : "x" NoSuchKeysym
        \\<a> <h> : "x\
        \\<a> <i> : eacute
        \\<a> <j> : Shift_L
        \\
    ;
    var t = try parseText(text, &files);
    defer t.deinit(T.allocator);
    try T.expectEqual(@as(usize, 12), t.skipped);
    try T.expectEqual(@as(usize, 2), t.entries);
    try T.expectEqualSlices(u21, &.{0xE9}, typed(&t, &.{ 'a', 'i' }));
    try T.expectEqual(@as(usize, 0), typed(&t, &.{ 'a', 'j' }).len); // a keysym with no character: an empty result
}

test "a string or sequence too long for the parser is skipped" {
    var files: Files = .{};
    defer files.deinit();
    const many = "<a> : \"" ++ comptime xs(65) ++ "\"\n";
    const bytes = "<a> <b> : \"" ++ comptime xs(257) ++ "\"\n";
    var t = try parseText(many ++ bytes, &files);
    defer t.deinit(T.allocator);
    try T.expectEqual(@as(usize, 2), t.skipped);
}

test "include: %H, %L, %S and a plain path; a missing or too deep one is ignored" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("/home/u/.XCompose.extra", "<Multi_key> <h> : \"h\"\n");
    try files.put("/sys/en/Compose", "<Multi_key> <l> : \"l\"\n");
    try files.put("/usr/share/X11/locale/en/Other", "<Multi_key> <s> : \"s\"\n");
    try files.put("/abs/file", "<Multi_key> <p> : \"p\"\n");
    try files.put("/loop", "include \"/loop\"\n<Multi_key> <o> : \"o\"\n");
    var t = try parseText(
        \\include "%H/.XCompose.extra"
        \\include "%L"
        \\include "%S/en/Other"
        \\include "/abs/file"
        \\include "/missing"
        \\include "%Q/x"
        \\include "/unclosed
        \\include no-quotes
        \\include
        \\include "/loop"
        \\
    , &files);
    defer t.deinit(T.allocator);
    for ("hlspo") |c| try T.expectEqualSlices(u21, &.{c}, typed(&t, &.{ keysym.multi_key, c }));

    // Without a value for a form, the include is ignored.
    var bare = try Table.init(T.allocator);
    defer bare.deinit(T.allocator);
    try bare.parse(T.allocator, "include \"%H/x\"\ninclude \"%L\"\n", .{}, files.source());
    try T.expectEqual(@as(usize, 0), bare.entries);
}

test "the locale name comes from LC_ALL, then LC_CTYPE, then LANG, then C, an empty one counting as unset" {
    try T.expectEqualStrings("a", localeName(.{ .lc_all = "a", .lc_ctype = "b", .lang = "c" }));
    try T.expectEqualStrings("b", localeName(.{ .lc_all = "", .lc_ctype = "b", .lang = "c" }));
    try T.expectEqualStrings("c", localeName(.{ .lang = "c" }));
    try T.expectEqualStrings("C", localeName(.{ .lang = "" }));
    try T.expectEqualStrings("C", localeName(.{}));
}

const compose_dir =
    \\# comment
    \\en_US.UTF-8/Compose  en_US.UTF-8
    \\en_US.UTF-8/Compose:  C
    \\en_US.UTF-8/Compose  de_DE.UTF-8
    \\iso8859-1/Compose  de_DE.ISO8859-1
    \\x
    \\
;
const locale_alias =
    \\# comment
    \\german: de_DE.ISO8859-1
    \\posix  C
    \\bad
    \\
;

test "the locale's Compose file is found through compose.dir, the alias file, and a normalised codeset" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("/x/compose.dir", compose_dir);
    try files.put("/x/locale.alias", locale_alias);
    const alloc = T.allocator;
    const cases = [_]struct { lang: ?[]const u8, want: ?[]const u8 }{
        .{ .lang = "en_US.UTF-8", .want = "/x/en_US.UTF-8/Compose" },
        .{ .lang = "EN_us.utf-8", .want = "/x/en_US.UTF-8/Compose" }, // names compare without case
        .{ .lang = "en_US.utf8", .want = "/x/en_US.UTF-8/Compose" },
        .{ .lang = "de_DE.UTF-8@euro", .want = null }, // an unknown modifier is no locale
        .{ .lang = null, .want = "/x/en_US.UTF-8/Compose" }, // C
        .{ .lang = "posix", .want = "/x/en_US.UTF-8/Compose" }, // through the alias file
        .{ .lang = "german", .want = "/x/iso8859-1/Compose" },
        .{ .lang = "klingon", .want = null },
        .{ .lang = "de_DE.ISO8859-1", .want = "/x/iso8859-1/Compose" }, // a codeset that is not UTF-8 is left alone
    };
    for (cases) |c| {
        const got = try localeComposePath(alloc, .{ .lang = c.lang, .system_dir = "/x" }, files.source());
        defer if (got) |g| alloc.free(g);
        if (c.want) |w| try T.expectEqualStrings(w, got.?) else try T.expectEqual(@as(?[]u8, null), got);
    }
    // Without compose.dir there is no locale file; without locale.alias only the listed names resolve.
    var none_ = Files{};
    defer none_.deinit();
    try T.expectEqual(@as(?[]u8, null), try localeComposePath(alloc, .{ .system_dir = "/x" }, none_.source()));
    try none_.put("/x/compose.dir", compose_dir);
    try T.expectEqual(@as(?[]u8, null), try localeComposePath(alloc, .{ .lang = "posix", .system_dir = "/x" }, none_.source()));
}

test "load: XCOMPOSEFILE first, then ~/.XCompose, then the locale's file; the first one readable is the only one" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("/x/compose.dir", compose_dir);
    try files.put("/x/en_US.UTF-8/Compose", "<Multi_key> <l> : \"locale\"\n");
    const env: Env = .{ .lang = "en_US.UTF-8", .home = "/h", .xcomposefile = "/env/compose", .system_dir = "/x" };

    var t = (try load(T.allocator, env, files.source())).?; // only the locale file exists
    try T.expectEqualSlices(u21, &.{ 'l', 'o', 'c', 'a', 'l', 'e' }, typed(&t, &.{ keysym.multi_key, 'l' }));
    t.deinit(T.allocator);

    try files.put("/h/.XCompose", "include \"%L\"\n<Multi_key> <l> : \"home\"\n");
    t = (try load(T.allocator, env, files.source())).?;
    try T.expectEqualSlices(u21, &.{ 'h', 'o', 'm', 'e' }, typed(&t, &.{ keysym.multi_key, 'l' })); // a later line wins over an include
    t.deinit(T.allocator);

    try files.put("/env/compose", "<Multi_key> <l> : \"env\"\n");
    t = (try load(T.allocator, env, files.source())).?;
    try T.expectEqualSlices(u21, &.{ 'e', 'n', 'v' }, typed(&t, &.{ keysym.multi_key, 'l' }));
    t.deinit(T.allocator);

    // An empty XCOMPOSEFILE or HOME is unset.
    t = (try load(T.allocator, .{ .lang = "en_US.UTF-8", .home = "", .xcomposefile = "", .system_dir = "/x" }, files.source())).?;
    try T.expectEqualSlices(u21, &.{ 'l', 'o', 'c', 'a', 'l', 'e' }, typed(&t, &.{ keysym.multi_key, 'l' }));
    t.deinit(T.allocator);

    // No file anywhere: no table.
    var empty = Files{};
    defer empty.deinit();
    try T.expect((try load(T.allocator, env, empty.source())) == null);
}

fn xs(comptime n: usize) []const u8 {
    const a: [n]u8 = @splat(0x78);
    return &a;
}

fn loadOnce(alloc: Allocator, files: *Files) !void {
    const env: Env = .{ .lang = "en_US.UTF-8", .home = "/h", .system_dir = "/x" };
    var t = (try load(alloc, env, files.source())) orelse return error.OutOfMemory; // a read that failed to allocate finds no file
    defer t.deinit(alloc);
}

test "loading survives an allocation failing at any point" {
    var files: Files = .{};
    defer files.deinit();
    try files.put("/x/compose.dir", compose_dir);
    try files.put("/x/en_US.UTF-8/Compose", "<Multi_key> <q> : \"q\"\n");
    try files.put("/h/.XCompose", "include \"%L\"\n<Multi_key> <l> : \"h\"\n");
    try T.checkAllAllocationFailures(T.allocator, loadOnce, .{&files});
}
