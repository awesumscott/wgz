//! Containers built by hand from `bitcode.zig` and `container.zig`, before the emitter exists: the smallest DXIL DXC's validator
//! accepts. `dxil_val_tests.zig` validates them; the X2 emitter's output for the same shader is checked against them.
const std = @import("std");
const bitcode = @import("bitcode.zig");
const container = @import("container.zig");

const Allocator = std.mem.Allocator;
const Item = bitcode.Item;

/// Block ids (LLVM 3.7 `LLVMBitCodes.h`).
const module_block = 8;
const constants_block = 11;
const function_block = 12;
const value_symtab_block = 14;
const metadata_block = 15;
const type_block = 17;

/// An unabbreviated record.
fn rec(code: u32, ops: []const u64) Item {
    return .{ .record = .{ .code = code, .ops = ops } };
}

/// The bytes of `text` as record operands, at comptime.
fn chars(comptime text: []const u8) []const u64 {
    comptime {
        var out: [text.len]u64 = undefined;
        for (text, &out) |c, *o| o.* = c;
        const final = out;
        return &final;
    }
}

/// `[numthreads(1, 1, 1)] void main() {}` as shader model 6.0, as DXC 1.10.2611 writes it (`fixtures/compute_empty.hlsl`) less
/// its abbreviations, `llvm.ident`, the metadata kind table, and the `STAT` and `HASH` parts, none of which the validator needs.
///
/// Types: 0 `void`, 1 `void ()`, 2 `void ()*`, 3 `metadata`, 4 `i32`. Values: 0 `@main`, then the i32 constants 1, 0, 10, 6, 4
/// (signed VBR: twice the value). Metadata ids, in record order: 0 `i32 1`, 1 `i32 0`, 2 `!{1, 0}` (`dx.version`), 3 `i32 10`,
/// 4 `!{1, 10}` (`dx.valver`), 5 `"cs"`, 6 `i32 6`, 7 `!{"cs", 6, 0}` (`dx.shaderModel`), 8 `@main`, 9 `"main"`, 10 `i32 4`,
/// 11 `!{1, 1, 1}`, 12 `!{4, !11}` (the numthreads tag and value), 13 `!{@main, "main", null, null, !12}` (`dx.entryPoints`).
/// A node's operands are ids plus one (0 is null); a named node's are ids.
pub const empty_compute_bitcode = [_]Item{.{
    .block = .{
        .id = module_block,
        .abbrev_width = 3,
        .items = &.{
            rec(1, &.{1}), // VERSION: relative value ids
            .{
                .block = .{
                    .id = type_block,
                    .abbrev_width = 4,
                    .items = &.{
                        rec(1, &.{5}), // NUMENTRY
                        rec(2, &.{}), // VOID
                        rec(21, &.{ 0, 0 }), // FUNCTION: not vararg, returns type 0
                        rec(8, &.{ 1, 0 }), // POINTER to type 1, address space 0
                        rec(16, &.{}), // METADATA
                        rec(7, &.{32}), // INTEGER i32
                    },
                },
            },
            rec(2, chars("dxil-ms-dx")), // TRIPLE
            rec(3, chars("e-m:e-p:32:32-i1:32-i8:32-i16:32-i32:32-i64:64-f16:32-f32:32-f64:64-n8:16:32:64")), // DATALAYOUT
            // FUNCTION: type 1, C calling convention, a definition, external linkage, and no attributes, alignment, section, ...
            rec(8, &.{ 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }),
            .{
                .block = .{
                    .id = constants_block,
                    .abbrev_width = 4,
                    .items = &.{
                        rec(1, &.{4}), // SETTYPE i32
                        rec(4, &.{2}), // INTEGER 1
                        rec(2, &.{}), // NULL
                        rec(4, &.{20}), // INTEGER 10
                        rec(4, &.{12}), // INTEGER 6
                        rec(4, &.{8}), // INTEGER 4
                    },
                },
            },
            .{
                .block = .{
                    .id = metadata_block,
                    .abbrev_width = 3,
                    .items = &.{
                        rec(2, &.{ 4, 1 }), // 0
                        rec(2, &.{ 4, 2 }), // 1
                        rec(3, &.{ 1, 2 }), // 2
                        rec(2, &.{ 4, 3 }), // 3
                        rec(3, &.{ 1, 4 }), // 4
                        rec(1, chars("cs")), // 5
                        rec(2, &.{ 4, 4 }), // 6
                        rec(3, &.{ 6, 7, 2 }), // 7
                        rec(2, &.{ 2, 0 }), // 8
                        rec(1, chars("main")), // 9
                        rec(2, &.{ 4, 5 }), // 10
                        rec(3, &.{ 1, 1, 1 }), // 11
                        rec(3, &.{ 11, 12 }), // 12
                        rec(3, &.{ 9, 10, 0, 0, 13 }), // 13
                        rec(4, chars("dx.version")),
                        rec(10, &.{2}),
                        rec(4, chars("dx.valver")),
                        rec(10, &.{4}),
                        rec(4, chars("dx.shaderModel")),
                        rec(10, &.{7}),
                        rec(4, chars("dx.entryPoints")),
                        rec(10, &.{13}),
                    },
                },
            },
            .{
                .block = .{
                    .id = value_symtab_block,
                    .abbrev_width = 4,
                    .items = &.{
                        rec(1, &[_]u64{0} ++ chars("main")), // ENTRY: value 0 is "main"
                    },
                },
            },
            .{
                .block = .{
                    .id = function_block,
                    .abbrev_width = 4,
                    .items = &.{
                        rec(1, &.{1}), // DECLAREBLOCKS
                        rec(10, &.{}), // RET void
                    },
                },
            },
        },
    },
}};

/// The `PSV0` part of the shader above, as DXC writes it for validator version 1.10: the runtime info's size (60) and the
/// runtime info (no stage-specific fields for compute, wave lane counts 0 and ~0, stage 5, no signature elements, 1x1x1 threads,
/// the entry name at string offset 1, no group-shared memory), no resources, the string table ("\0main" padded to 8), and no
/// semantic indices.
pub const empty_compute_psv0 = blk: {
    var p: [84]u8 = @splat(0);
    std.mem.writeInt(u32, p[0..4], 60, .little);
    std.mem.writeInt(u32, p[24..28], 0xffff_ffff, .little);
    p[28] = 5;
    for (0..3) |i| std.mem.writeInt(u32, p[40 + 4 * i ..][0..4], 1, .little);
    std.mem.writeInt(u32, p[52..56], 1, .little);
    std.mem.writeInt(u32, p[68..72], 8, .little);
    @memcpy(p[73..77], "main");
    break :blk p;
};

/// An empty signature part (`ISG1`, `OSG1`): no parameters, and the parameter table's offset, 8.
pub const empty_signature = [8]u8{ 0, 0, 0, 0, 8, 0, 0, 0 };

/// The whole container of the shader above: `SFI0` (no features), `ISG1`, `OSG1`, `PSV0` and `DXIL`, in DXC's order, signed.
/// Owned by the caller.
pub fn emptyCompute(gpa: Allocator) Allocator.Error![]u8 {
    const code = try bitcode.write(gpa, &empty_compute_bitcode);
    defer gpa.free(code);
    const program = try container.writeProgram(gpa, .{ .kind = .compute, .model = .{ .major = 6, .minor = 0 }, .dxil = .{ .major = 1, .minor = 0 }, .bitcode = code });
    defer gpa.free(program);
    return container.write(gpa, &.{
        .{ .code = "SFI0".*, .data = &@as([8]u8, @splat(0)) },
        .{ .code = "ISG1".*, .data = &empty_signature },
        .{ .code = "OSG1".*, .data = &empty_signature },
        .{ .code = "PSV0".*, .data = &empty_compute_psv0 },
        .{ .code = "DXIL".*, .data = program },
    });
}

const testing = std.testing;

test "the empty compute shader's parts other than DXIL are DXC's own" {
    const c = try container.parse(testing.allocator, container.dxc_fixtures[0].bytes);
    defer testing.allocator.free(c.parts);
    const mine = try emptyCompute(testing.allocator);
    defer testing.allocator.free(mine);
    const m = try container.parse(testing.allocator, mine);
    defer testing.allocator.free(m.parts);
    for ([_]*const [4]u8{ "SFI0", "ISG1", "OSG1", "PSV0" }) |code| try testing.expectEqualSlices(u8, c.part(code).?, m.part(code).?);
    try testing.expectEqualSlices(u8, &m.digest, &container.digest(mine));
}
