//! `wgsl-oracle`: runs naga and Tint over WGSL files and compares their verdicts with what each file's header expects
//! (`zig build wgsl-oracle [-- files...]`).
//!
//! usage: wgsl_oracle --naga <wgsl_naga exe> --tint <wgsl_tint.cjs> --cases <dir> --scratch <dir> [file.wgsl...]
//!        Without files it takes every `<dir>/<phase>/*.wgsl` (the build's copy of `src/port/wgsl/cases`) and `<dir>/corpus/*.wgsl`.
//!        A file with a case header (`// expect: ...`, see `src/port/wgsl/case.zig`) is checked: each oracle must give the
//!        verdict the header implies (`// naga:` and `// tint:` lines override), and a Tint rejection must be at the position
//!        and with the first message line `expect: reject` states, unless a `// tint:` line says Tint rejects for its own reason. A corpus file without a header must be accepted by both;
//!        one with a header (a measured `naga:` or `tint:` disagreement) is checked like a case.
//!        A file given on the command line without a header is only reported: naga, Tint and the front end side by side.
//!        Tint printing nothing means `wgsl_tint.cjs` skipped (no Playwright or Chromium): said loudly, only naga is checked.
//!        The oracles are asked about a file without its `wgz_` extensions (`oracleText`), which neither knows: a copy written
//!        into the scratch directory when the file has any.
//!        Exit 1 on any failed check.
const std = @import("std");
const wgsl = @import("wgsl");
const case = wgsl.case;

/// One oracle's answer for a file, as `wgsl_naga` and `wgsl_tint.cjs` print it.
const Answer = struct {
    file: []const u8,
    accept: bool,
    line: u32 = 0,
    col: u32 = 0,
    message: ?[]const u8 = null,
    text: ?[]const u8 = null,
};

const Answers = std.StringHashMapUnmanaged(Answer);

fn parseAnswers(arena: std.mem.Allocator, jsonl: []const u8) !Answers {
    var map: Answers = .empty;
    var lines = std.mem.splitScalar(u8, jsonl, '\n');
    while (lines.next()) |line| {
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const a = try std.json.parseFromSliceLeaky(Answer, arena, line, .{ .ignore_unknown_fields = true });
        try map.put(arena, a.file, a);
    }
    return map;
}

fn word(accept: bool) []const u8 {
    return if (accept) "accept" else "reject";
}

/// The failures of one case: each oracle's verdict against what the header implies, and Tint's position and first line against
/// `expect: reject` when no `tint:` line overrides it.
/// An oracle that gave no answer (`null`) is not checked. Messages are allocated from `arena`.
fn judge(arena: std.mem.Allocator, h: case.Header, naga: ?Answer, tint: ?Answer) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (naga) |n| {
        if (n.accept != h.oracleAccepts(.naga)) try out.append(arena, try std.fmt.allocPrint(arena, "naga {s}s, expected {s}", .{ word(n.accept), word(h.oracleAccepts(.naga)) }));
    }
    if (tint) |t| {
        if (t.accept != h.oracleAccepts(.tint)) {
            try out.append(arena, try std.fmt.allocPrint(arena, "Tint {s}s, expected {s}", .{ word(t.accept), word(h.oracleAccepts(.tint)) }));
        } else if (!t.accept and h.expect == .reject and h.tint == null) {
            const want = h.expect.reject;
            const got_message = t.message orelse "";
            if (t.line != want.line or t.col != want.col or !std.mem.eql(u8, got_message, want.message)) {
                try out.append(arena, try std.fmt.allocPrint(arena, "Tint rejects at {d}:{d} {s}, expected {d}:{d} {s}", .{ t.line, t.col, got_message, want.line, want.col, want.message }));
            }
        }
    }
    return out.items;
}

fn describeExpect(arena: std.mem.Allocator, e: case.Expect) ![]const u8 {
    return switch (e) {
        .accept => "accept",
        .reject => |r| try std.fmt.allocPrint(arena, "reject {d}:{d} {s}", .{ r.line, r.col, r.message }),
        .unsupported => |c| try std.fmt.allocPrint(arena, "unsupported {s}", .{c}),
    };
}

fn answerWord(a: ?Answer) []const u8 {
    return if (a) |x| word(x.accept) else "-";
}

/// A case path shortened to `phase/name.wgsl`.
fn shortName(path: []const u8) []const u8 {
    var cut = path.len;
    var seen: usize = 0;
    while (cut > 0) : (cut -= 1) {
        if (path[cut - 1] == '/') {
            seen += 1;
            if (seen == 2) break;
        }
    }
    return path[cut..];
}

const Totals = struct { checked: usize = 0, failed: usize = 0, reported: usize = 0 };

/// Judges or reports one file, writing its line(s) to `w`; the disagreements (a header with a `naga:` or `tint:` line) go to `table`.
fn doFile(arena: std.mem.Allocator, w: *std.Io.Writer, table: *std.Io.Writer, totals: *Totals, path: []const u8, text: []const u8, accept_default: bool, naga: ?Answer, tint: ?Answer) !void {
    const header: ?case.Header = case.parseHeader(text) catch |e| switch (e) {
        error.MissingExpect => if (accept_default) case.Header{ .expect = .accept } else null,
        else => {
            totals.checked += 1;
            totals.failed += 1;
            try w.print("FAIL {s}: bad case header: {s}\n", .{ shortName(path), @errorName(e) });
            return;
        },
    };
    const h = header orelse {
        totals.reported += 1;
        var r = try wgsl.compile(arena, .{ .path = path, .text = text });
        defer r.deinit();
        const front = if (r.diagnostics.len == 0) "accept" else "reject";
        try w.print("{s}: naga {s}, Tint {s}, front end {s}\n", .{ shortName(path), answerWord(naga), answerWord(tint), front });
        if (naga) |n| if (n.message) |m| try w.print("  naga: {s}\n", .{firstLine(m)});
        if (tint) |t| if (t.message) |m| try w.print("  Tint: {d}:{d} {s}\n", .{ t.line, t.col, firstLine(m) });
        return;
    };
    totals.checked += 1;
    const failures = try judge(arena, h, naga, tint);
    if (failures.len == 0) {
        try w.print("PASS {s}\n", .{shortName(path)});
    } else {
        totals.failed += 1;
        for (failures) |f| try w.print("FAIL {s}: {s}\n", .{ shortName(path), f });
    }
    if (h.naga != null or h.tint != null) {
        try table.print("| {s} | Tint {s} | naga {s} | front end {s} |\n", .{ shortName(path), answerWord(tint), answerWord(naga), try describeExpect(arena, h.expect) });
    }
}

/// `text` with each of wgz's own extensions (`wgz_<feature>`, a `directives.Extension`) left out of its `enable` directives, a directive naming nothing else left as an empty line
/// (so positions stay where they were); null when it has none. The oracles know none of wgz's own extensions, and a native
/// construct is spelled as naga spells it (docs/design/native-features.md, "Shaders").
fn oracleText(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var changed = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) try out.append(arena, '\n');
        first = false;
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, trimmed, "enable ") or std.mem.indexOf(u8, trimmed, "wgz_") == null) {
            try out.appendSlice(arena, line);
            continue;
        }
        changed = true;
        const names = std.mem.trimEnd(u8, trimmed["enable ".len..], " ;");
        var kept: std.ArrayList(u8) = .empty;
        var it = std.mem.tokenizeAny(u8, names, ", ");
        while (it.next()) |name| {
            if (std.mem.startsWith(u8, name, "wgz_") and std.meta.stringToEnum(wgsl.directives.Extension, name) != null) continue;
            try kept.appendSlice(arena, if (kept.items.len == 0) "enable " else ", ");
            try kept.appendSlice(arena, name);
        }
        if (kept.items.len != 0) try out.print(arena, "{s};", .{kept.items});
    }
    return if (changed) out.items else null;
}

/// The paths to ask the oracles about for `files`: a file's own, or its `oracleText` written into `scratch`.
fn oraclePaths(arena: std.mem.Allocator, io: std.Io, scratch: []const u8, files: []const []const u8) ![]const []const u8 {
    const out = try arena.alloc([]const u8, files.len);
    var dir = try std.Io.Dir.cwd().createDirPathOpen(io, scratch, .{});
    defer dir.close(io);
    for (files, out, 0..) |path, *asked, i| {
        asked.* = path;
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch continue; // reported by `compare`
        const dropped = try oracleText(arena, text) orelse continue;
        const name = try std.fmt.allocPrint(arena, "{d}.wgsl", .{i});
        try dir.writeFile(io, .{ .sub_path = name, .data = dropped });
        asked.* = try std.Io.Dir.path.join(arena, &.{ scratch, name });
    }
    return out;
}

fn firstLine(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, '\n') orelse s.len];
}

/// Compares the oracles' JSON lines (`naga_out`, `tint_out`) for `files`, which they were asked about as `asked`, with their
/// headers. Files from index `accept_from` on are corpus files (accept unless a header says otherwise). Returns whether every check passed.
fn compare(arena: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, naga_out: []const u8, tint_out: []const u8, files: []const []const u8, asked: []const []const u8, accept_from: usize) !bool {
    const naga = try parseAnswers(arena, naga_out);
    const tint = try parseAnswers(arena, tint_out);
    const tint_skipped = tint.count() == 0 and files.len != 0;
    if (tint_skipped) try w.writeAll("Tint: SKIPPED (no results; Playwright or Chromium missing?). Only naga is checked.\n");
    var table: std.Io.Writer.Allocating = .init(arena);
    var totals: Totals = .{};
    for (files, asked, 0..) |path, as, i| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |e| {
            totals.checked += 1;
            totals.failed += 1;
            try w.print("FAIL {s}: cannot read: {s}\n", .{ path, @errorName(e) });
            continue;
        };
        const n = naga.get(as) orelse {
            totals.checked += 1;
            totals.failed += 1;
            try w.print("FAIL {s}: naga gave no answer\n", .{shortName(path)});
            continue;
        };
        try doFile(arena, w, &table.writer, &totals, path, text, i >= accept_from, n, tint.get(as));
    }
    if (table.written().len != 0) {
        try w.writeAll("\nDisagreements (cases with a naga: or tint: line):\n");
        try w.writeAll(table.written());
    }
    try w.print("\nwgsl-oracle: {d} checked, {d} failed, {d} reported only{s}\n", .{ totals.checked, totals.failed, totals.reported, if (tint_skipped) ", Tint skipped" else "" });
    return totals.failed == 0;
}

fn lessString(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The `.wgsl` files of `<cases>/<phase>/` for every phase but `corpus`, sorted, then those of `<cases>/corpus/`; `corpus_at` receives the index where the corpus starts.
fn caseFiles(arena: std.mem.Allocator, io: std.Io, cases: []const u8, corpus_at: *usize) ![]const []const u8 {
    var dir = try std.Io.Dir.cwd().openDir(io, cases, .{ .iterate = true });
    defer dir.close(io);
    var phases: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| if (e.kind == .directory and !std.mem.eql(u8, e.name, "corpus")) try phases.append(arena, try arena.dupe(u8, e.name));
    std.mem.sort([]const u8, phases.items, {}, lessString);
    try phases.append(arena, "corpus");
    var out: std.ArrayList([]const u8) = .empty;
    for (phases.items) |phase| {
        if (std.mem.eql(u8, phase, "corpus")) corpus_at.* = out.items.len;
        var sub = dir.openDir(io, phase, .{ .iterate = true }) catch |e| switch (e) {
            error.FileNotFound => continue,
            else => return e,
        };
        defer sub.close(io);
        const start = out.items.len;
        var files = sub.iterate();
        while (try files.next(io)) |f| {
            if (f.kind == .file and std.mem.endsWith(u8, f.name, ".wgsl")) try out.append(arena, try std.Io.Dir.path.join(arena, &.{ cases, phase, f.name }));
        }
        std.mem.sort([]const u8, out.items[start..], {}, lessString);
    }
    return out.items;
}

fn runOracle(arena: std.mem.Allocator, io: std.Io, argv: []const []const u8) ![]const u8 {
    const r = try std.process.run(arena, io, .{ .argv = argv });
    if (r.stderr.len != 0) std.debug.print("{s}", .{r.stderr});
    if (!r.term.success()) return error.OracleFailed;
    return r.stdout;
}

fn usage(w: *std.Io.Writer) !bool {
    try w.writeAll("usage: wgsl_oracle --naga <wgsl_naga exe> --tint <wgsl_tint.cjs> --cases <dir> --scratch <dir> [file.wgsl...]\n");
    return false;
}

fn run(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, args: []const [:0]const u8) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var naga_exe: ?[]const u8 = null;
    var tint_script: ?[]const u8 = null;
    var cases_dir: ?[]const u8 = null;
    var scratch: ?[]const u8 = null;
    var given: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const flag: *?[]const u8 = if (std.mem.eql(u8, args[i], "--naga")) &naga_exe else if (std.mem.eql(u8, args[i], "--tint")) &tint_script else if (std.mem.eql(u8, args[i], "--cases")) &cases_dir else if (std.mem.eql(u8, args[i], "--scratch")) &scratch else {
            try given.append(arena, args[i]);
            continue;
        };
        i += 1;
        if (i == args.len) return usage(w);
        flag.* = args[i];
    }
    if (naga_exe == null or tint_script == null or cases_dir == null or scratch == null) return usage(w);
    var files: []const []const u8 = given.items;
    var accept_from: usize = std.math.maxInt(usize);
    if (files.len == 0) files = try caseFiles(arena, io, cases_dir.?, &accept_from);
    const asked = try oraclePaths(arena, io, scratch.?, files);
    const naga_out = try runOracle(arena, io, try std.mem.concat(arena, []const u8, &.{ &.{naga_exe.?}, asked }));
    const tint_out = try runOracle(arena, io, try std.mem.concat(arena, []const u8, &.{ &.{ "node", tint_script.? }, asked }));
    return compare(arena, io, w, naga_out, tint_out, files, asked, accept_from);
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    const ok = run(init.gpa, init.io, &out.writer, argv[1..]) catch |e| blk: {
        try out.writer.print("wgsl_oracle: {s}\n", .{@errorName(e)});
        break :blk false;
    };
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
    if (!ok) std.process.exit(1);
}

fn expectJudge(header: []const u8, naga: ?Answer, tint: ?Answer, want: []const []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const got = try judge(arena_state.allocator(), try case.parseHeader(header), naga, tint);
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try std.testing.expectEqualStrings(w, g);
}

test "a reject case needs both oracles to reject, and Tint at the stated position" {
    const h = "// expect: reject 1:21 unable to parse right side of + expression\n";
    const tint_ok: Answer = .{ .file = "", .accept = false, .line = 1, .col = 21, .message = "unable to parse right side of + expression" };
    try expectJudge(h, .{ .file = "", .accept = false }, tint_ok, &.{});
    try expectJudge(h, .{ .file = "", .accept = true }, tint_ok, &.{"naga accepts, expected reject"});
    try expectJudge(h, null, .{ .file = "", .accept = true }, &.{"Tint accepts, expected reject"});
    var moved = tint_ok;
    moved.col = 20;
    try expectJudge(h, null, moved, &.{"Tint rejects at 1:20 unable to parse right side of + expression, expected 1:21 unable to parse right side of + expression"});
    moved = tint_ok;
    moved.message = null;
    try expectJudge(h, null, moved, &.{"Tint rejects at 1:21 , expected 1:21 unable to parse right side of + expression"});
}

test "overrides name the oracle that differs, and an overridden reject is not compared with expect" {
    const h = "// expect: reject 5:1 m\n// tint: accept\n// naga: reject\n";
    try expectJudge(h, .{ .file = "", .accept = false }, .{ .file = "", .accept = true }, &.{});
    try expectJudge(h, .{ .file = "", .accept = true }, .{ .file = "", .accept = false }, &.{ "naga accepts, expected reject", "Tint rejects, expected accept" });
    try expectJudge("// expect: accept\n// tint: reject\n", null, .{ .file = "", .accept = false, .line = 9, .col = 9, .message = "x" }, &.{});
    // A `tint: reject` beside an expected reject says Tint rejects for a reason of its own (its device lacks the extension), so
    // its position is not compared.
    try expectJudge("// expect: reject 5:1 m\n// tint: reject\n", null, .{ .file = "", .accept = false, .line = 3, .col = 8, .message = "x" }, &.{});
}

test "parseAnswers reads JSON lines and ignores unknown fields" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const m = try parseAnswers(arena_state.allocator(),
        \\{"file":"a","accept":true}
        \\
        \\{"file":"b","accept":false,"line":2,"col":3,"message":"m","text":"t\nu","extra":1}
        \\
    );
    try std.testing.expect(m.get("a").?.accept);
    try std.testing.expectEqual(@as(u32, 3), m.get("b").?.col);
    try std.testing.expectEqualStrings("t\nu", m.get("b").?.text.?);
    try std.testing.expectEqual(@as(?Answer, null), m.get("c"));
}

test "the oracles are asked without wgz's extensions, the lines kept where they were" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expect(try oracleText(a, "enable f16;\nfn f() {}\n") == null);
    try std.testing.expectEqualStrings("\nfn f() {}\n", (try oracleText(a, "enable wgz_binding_arrays;\nfn f() {}\n")).?);
    try std.testing.expectEqualStrings("// c\nenable f16, subgroups;\n\nx", (try oracleText(a, "// c\nenable f16, wgz_shader_int64,subgroups;\n  enable wgz_binding_arrays, wgz_shader_int64_atomics ;\nx")).?);
    // A name wgz does not know is left for the oracles to refuse.
    try std.testing.expectEqualStrings("enable f16, wgz_bogus;", (try oracleText(a, "enable f16, wgz_bogus, wgz_shader_int64;")).?);
}

test "shortName keeps the last two path components" {
    try std.testing.expectEqualStrings("parse/a.wgsl", shortName("/x/cases/parse/a.wgsl"));
    try std.testing.expectEqualStrings("parse/a.wgsl", shortName("parse/a.wgsl"));
    try std.testing.expectEqualStrings("a.wgsl", shortName("a.wgsl"));
}

test "doFile passes, fails, reports and tabulates" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.Io.Writer.Allocating = .init(arena);
    var table: std.Io.Writer.Allocating = .init(arena);
    var totals: Totals = .{};
    const yes: Answer = .{ .file = "", .accept = true };
    const no: Answer = .{ .file = "", .accept = false, .line = 1, .col = 1, .message = "m\nn" };
    try doFile(arena, &out.writer, &table.writer, &totals, "c/p/a.wgsl", "// expect: accept\n", false, yes, yes);
    try doFile(arena, &out.writer, &table.writer, &totals, "c/p/b.wgsl", "// expect: accept\n", false, no, yes);
    const tint_no: Answer = .{ .file = "", .accept = false, .line = 1, .col = 1, .message = "m" };
    try doFile(arena, &out.writer, &table.writer, &totals, "c/p/c.wgsl", "// expect: reject 1:1 m\n// naga: accept\n", false, yes, tint_no);
    try doFile(arena, &out.writer, &table.writer, &totals, "c/p/d.wgsl", "fn f() {}\n", true, yes, yes);
    try doFile(arena, &out.writer, &table.writer, &totals, "c/p/e.wgsl", "fn f() {}\n", false, yes, null);
    try doFile(arena, &out.writer, &table.writer, &totals, "c/p/f.wgsl", "fn f() { let x = 1 +; }\n", false, no, no);
    try doFile(arena, &out.writer, &table.writer, &totals, "c/p/g.wgsl", "// expect: nonsense\n", false, yes, yes);
    try std.testing.expectEqual(@as(usize, 5), totals.checked);
    try std.testing.expectEqual(@as(usize, 2), totals.failed);
    try std.testing.expectEqual(@as(usize, 2), totals.reported);
    try std.testing.expectEqualStrings(
        \\PASS p/a.wgsl
        \\FAIL p/b.wgsl: naga rejects, expected accept
        \\PASS p/c.wgsl
        \\PASS p/d.wgsl
        \\p/e.wgsl: naga accept, Tint -, front end accept
        \\p/f.wgsl: naga reject, Tint reject, front end reject
        \\  naga: m
        \\  Tint: 1:1 m
        \\FAIL p/g.wgsl: bad case header: BadExpect
        \\
    , out.written());
    try std.testing.expectEqualStrings("| p/c.wgsl | Tint reject | naga accept | front end reject 1:1 m |\n", table.written());
}
