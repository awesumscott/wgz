//! A disassembler for the subset of SPIR-V the emitter writes, for the golden files and for reading test failures. It prints opcode
//! and enumerant names from `spec.zig` and ids as `%N`, one instruction per line, and is not a general tool. It keeps the goldens in
//! the wgz test module, which never links SPIRV-Tools (C++); spirv-dis is `zig build spirv` and `spirv_tools.disassemble`.
//!
//! The operand shape of every opcode is a string, one character per operand: `t` result type, `r` result id (printed first, as
//! `%N = `), `i` id, `l` literal, `s` literal string, `S` storage class, `c` capability, `x` execution model, `f` image format,
//! `a` addressing model, `y` memory model, `o` image operands mask, `e` GLSL.std.450 instruction, `d` a decoration with its
//! operands, `m` an execution mode with its operands. A trailing `*` repeats the previous character to the end; operands beyond
//! the shape print as literals.
const std = @import("std");
const spec = @import("spec.zig");
const reader = @import("reader.zig");

const Allocator = std.mem.Allocator;

const Shape = struct { spec.Op, []const u8 };

const shapes = [_]Shape{
    .{ .Name, "is" },
    .{ .MemberName, "ils" },
    .{ .Extension, "s" },
    .{ .ExtInstImport, "rs" },
    .{ .ExtInst, "triei*" },
    .{ .MemoryModel, "ay" },
    .{ .EntryPoint, "xisi*" },
    .{ .ExecutionMode, "im" },
    .{ .Capability, "c" },
    .{ .TypeVoid, "r" },
    .{ .TypeBool, "r" },
    .{ .TypeInt, "rll" },
    .{ .TypeFloat, "rl" },
    .{ .TypeVector, "ril" },
    .{ .TypeMatrix, "ril" },
    .{ .TypeImage, "rilllllf" },
    .{ .TypeSampler, "r" },
    .{ .TypeSampledImage, "ri" },
    .{ .TypeArray, "rii" },
    .{ .TypeRuntimeArray, "ri" },
    .{ .TypeStruct, "ri*" },
    .{ .TypePointer, "rSi" },
    .{ .TypeFunction, "ri*" },
    .{ .ConstantTrue, "tr" },
    .{ .ConstantFalse, "tr" },
    .{ .Constant, "trl*" },
    .{ .ConstantComposite, "tri*" },
    .{ .ConstantNull, "tr" },
    .{ .Function, "trli" },
    .{ .FunctionParameter, "tr" },
    .{ .FunctionEnd, "" },
    .{ .FunctionCall, "trii*" },
    .{ .Variable, "trSi" },
    .{ .Load, "tri" },
    .{ .Store, "ii" },
    .{ .AccessChain, "trii*" },
    .{ .ArrayLength, "triil" },
    .{ .Decorate, "id" },
    .{ .MemberDecorate, "ild" },
    .{ .VectorExtractDynamic, "trii" },
    .{ .VectorShuffle, "triil*" },
    .{ .CompositeConstruct, "tri*" },
    .{ .CompositeExtract, "tril*" },
    .{ .SampledImage, "trii" },
    .{ .ImageSampleImplicitLod, "triioi*" },
    .{ .ImageSampleExplicitLod, "triioi*" },
    .{ .ImageFetch, "triioi*" },
    .{ .ImageRead, "triioi*" },
    .{ .ImageWrite, "iiioi*" },
    .{ .ImageQuerySizeLod, "trii" },
    .{ .ImageQuerySize, "tri" },
    .{ .ImageQueryLevels, "tri" },
    .{ .ConvertFToU, "tri" },
    .{ .ConvertFToS, "tri" },
    .{ .ConvertSToF, "tri" },
    .{ .ConvertUToF, "tri" },
    .{ .FConvert, "tri" },
    .{ .UConvert, "tri" },
    .{ .SConvert, "tri" },
    .{ .Bitcast, "tri" },
    .{ .SNegate, "tri" },
    .{ .FNegate, "tri" },
    .{ .IAdd, "trii" },
    .{ .FAdd, "trii" },
    .{ .ISub, "trii" },
    .{ .FSub, "trii" },
    .{ .IMul, "trii" },
    .{ .FMul, "trii" },
    .{ .UDiv, "trii" },
    .{ .SDiv, "trii" },
    .{ .FDiv, "trii" },
    .{ .UMod, "trii" },
    .{ .SRem, "trii" },
    .{ .FRem, "trii" },
    .{ .VectorTimesMatrix, "trii" },
    .{ .MatrixTimesScalar, "trii" },
    .{ .MatrixTimesVector, "trii" },
    .{ .MatrixTimesMatrix, "trii" },
    .{ .Dot, "trii" },
    .{ .LogicalEqual, "trii" },
    .{ .LogicalNotEqual, "trii" },
    .{ .LogicalOr, "trii" },
    .{ .LogicalAnd, "trii" },
    .{ .LogicalNot, "tri" },
    .{ .Select, "triii" },
    .{ .IEqual, "trii" },
    .{ .INotEqual, "trii" },
    .{ .UGreaterThan, "trii" },
    .{ .SGreaterThan, "trii" },
    .{ .UGreaterThanEqual, "trii" },
    .{ .SGreaterThanEqual, "trii" },
    .{ .ULessThan, "trii" },
    .{ .SLessThan, "trii" },
    .{ .ULessThanEqual, "trii" },
    .{ .SLessThanEqual, "trii" },
    .{ .FOrdEqual, "trii" },
    .{ .FUnordNotEqual, "trii" },
    .{ .FOrdLessThan, "trii" },
    .{ .FOrdGreaterThan, "trii" },
    .{ .FOrdLessThanEqual, "trii" },
    .{ .FOrdGreaterThanEqual, "trii" },
    .{ .ShiftRightLogical, "trii" },
    .{ .ShiftRightArithmetic, "trii" },
    .{ .ShiftLeftLogical, "trii" },
    .{ .BitwiseOr, "trii" },
    .{ .BitwiseXor, "trii" },
    .{ .BitwiseAnd, "trii" },
    .{ .Not, "tri" },
    .{ .Fwidth, "tri" },
    .{ .All, "tri" },
    .{ .ControlBarrier, "iii" },
    .{ .Phi, "tri*" },
    .{ .LoopMerge, "iil" },
    .{ .SelectionMerge, "il" },
    .{ .Label, "r" },
    .{ .Branch, "i" },
    .{ .BranchConditional, "iiil*" },
    .{ .Return, "" },
    .{ .ReturnValue, "i" },
    .{ .Kill, "" },
    .{ .Unreachable, "" },
    .{ .DemoteToHelperInvocation, "" },
    .{ .AtomicLoad, "triii" },
    .{ .AtomicStore, "iiii" },
    .{ .AtomicExchange, "triiii" },
    .{ .AtomicCompareExchange, "triiiiii" },
    .{ .AtomicIAdd, "triiii" },
    .{ .AtomicISub, "triiii" },
    .{ .AtomicSMin, "triiii" },
    .{ .AtomicUMin, "triiii" },
    .{ .AtomicSMax, "triiii" },
    .{ .AtomicUMax, "triiii" },
    .{ .AtomicAnd, "triiii" },
    .{ .AtomicOr, "triiii" },
    .{ .AtomicXor, "triiii" },
    .{ .GroupNonUniformElect, "tri" },
    .{ .GroupNonUniformAll, "trii" },
    .{ .GroupNonUniformAny, "trii" },
    .{ .GroupNonUniformBroadcast, "triii" },
    .{ .GroupNonUniformBroadcastFirst, "trii" },
    .{ .GroupNonUniformBallot, "trii" },
    .{ .GroupNonUniformShuffle, "triii" },
    .{ .GroupNonUniformShuffleXor, "triii" },
    .{ .GroupNonUniformShuffleUp, "triii" },
    .{ .GroupNonUniformShuffleDown, "triii" },
    .{ .GroupNonUniformIAdd, "trili" },
    .{ .GroupNonUniformFAdd, "trili" },
    .{ .GroupNonUniformIMul, "trili" },
    .{ .GroupNonUniformFMul, "trili" },
    .{ .GroupNonUniformSMin, "trili" },
    .{ .GroupNonUniformUMin, "trili" },
    .{ .GroupNonUniformFMin, "trili" },
    .{ .GroupNonUniformSMax, "trili" },
    .{ .GroupNonUniformUMax, "trili" },
    .{ .GroupNonUniformFMax, "trili" },
    .{ .GroupNonUniformBitwiseAnd, "trili" },
    .{ .GroupNonUniformBitwiseOr, "trili" },
    .{ .GroupNonUniformBitwiseXor, "trili" },
    .{ .GroupNonUniformQuadBroadcast, "triii" },
    .{ .GroupNonUniformQuadSwap, "triii" },
};

/// What one character of a shape means.
const Kind = enum(u8) {
    type_id = 't',
    result = 'r',
    id = 'i',
    literal = 'l',
    string = 's',
    storage_class = 'S',
    capability = 'c',
    execution_model = 'x',
    image_format = 'f',
    addressing_model = 'a',
    memory_model = 'y',
    image_operands = 'o',
    glsl = 'e',
    decoration = 'd',
    execution_mode = 'm',
};

comptime {
    @setEvalBranchQuota(20_000);
    for (shapes) |s| {
        for (s[1]) |c| {
            if (c != '*' and std.enums.fromInt(Kind, c) == null) @compileError("bad operand shape character");
        }
    }
}

/// The shape of each opcode, indexed by its number; null for an opcode not in `spec.Op`.
const shape_of = blk: {
    var table: [8192]?[]const u8 = @splat(null);
    for (shapes) |s| table[@backingInt(s[0])] = s[1];
    break :blk table;
};

/// Writes a space, then the name of enumerant `v` of `E`, or its number when the subset has no such enumerant.
fn enumName(w: *std.Io.Writer, comptime E: type, v: u32) std.Io.Writer.Error!void {
    try w.writeByte(' ');
    if (std.enums.fromInt(E, v)) |e| try w.writeAll(@tagName(e)) else try w.print("{d}", .{v});
}

/// Writes a space, then the mask `v` of `ImageOperands` as `A|B`, or `None`.
fn imageOperands(w: *std.Io.Writer, v: u32) std.Io.Writer.Error!void {
    try w.writeByte(' ');
    if (v == 0) return w.writeAll("None");
    var first = true;
    inline for (.{ spec.ImageOperands.Lod, spec.ImageOperands.ConstOffset }) |bit| {
        if (v & @backingInt(bit) != 0) {
            if (!first) try w.writeByte('|');
            try w.writeAll(@tagName(bit));
            first = false;
        }
    }
}

/// The result type of `inst`, its first operand; null for an instruction without one.
pub fn resultType(inst: reader.Inst) ?u32 {
    const shape = shape_of[@backingInt(inst.op)].?;
    return if (shape.len > 0 and shape[0] == 't') inst.operands[0] else null;
}

/// Writes the disassembly of `words`, which must be a well-formed module (as `reader.Reader` accepts it).
pub fn print(w: *std.Io.Writer, words: []const u32) (reader.Error || std.Io.Writer.Error)!void {
    var r: reader.Reader = try .init(words);
    try w.print("; SPIR-V 1.3, bound {d}\n", .{r.bound()});
    while (try r.next()) |inst| {
        const shape = shape_of[@backingInt(inst.op)].?;
        if (std.mem.indexOfScalar(u8, shape, 'r')) |k| try w.print("%{d} = ", .{inst.operands[k]});
        try w.print("Op{s}", .{@tagName(inst.op)});
        var at: usize = 0;
        var sh: usize = 0;
        while (at < inst.operands.len) : (sh += 1) {
            var c: u8 = if (sh < shape.len) shape[sh] else 'l';
            if (c == '*') {
                sh -= 1;
                c = shape[sh];
            }
            const v = inst.operands[at];
            switch (@as(Kind, @fromBackingInt(@intCast(c)))) {
                .result => {},
                .type_id, .id => try w.print(" %{d}", .{v}),
                .literal => try w.print(" {d}", .{v}),
                .string => {
                    const str = inst.string(at);
                    try w.print(" \"{s}\"", .{str.text});
                    at = str.next;
                    continue;
                },
                .storage_class => try enumName(w, spec.StorageClass, v),
                .capability => try enumName(w, spec.Capability, v),
                .execution_model => try enumName(w, spec.ExecutionModel, v),
                .image_format => try enumName(w, spec.ImageFormat, v),
                .addressing_model => try enumName(w, spec.AddressingModel, v),
                .memory_model => try enumName(w, spec.MemoryModel, v),
                .image_operands => try imageOperands(w, v),
                .glsl => try enumName(w, spec.Glsl, v),
                .decoration => {
                    try enumName(w, spec.Decoration, v);
                    // A built-in decoration names its built-in; any operands left print as literals.
                    if (v == @backingInt(spec.Decoration.BuiltIn)) {
                        at += 1;
                        try enumName(w, spec.BuiltIn, inst.operands[at]);
                    }
                    sh = shape.len;
                },
                .execution_mode => {
                    try enumName(w, spec.ExecutionMode, v);
                    sh = shape.len;
                },
            }
            at += 1;
        }
        try w.writeByte('\n');
    }
}

/// The disassembly of `words`, allocated from `gpa`.
pub fn disassemble(gpa: Allocator, words: []const u32) (reader.Error || Allocator.Error)![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    print(&out.writer, words) catch |e| switch (e) {
        error.WriteFailed => return error.OutOfMemory,
        else => |other| return other,
    };
    return out.toOwnedSlice();
}

test "a module disassembles with names for the opcodes and enumerants" {
    const builder = @import("builder.zig");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b = builder.Builder.init(arena.allocator());
    try b.capability(.Shader);
    try b.put(&b.memory_model, .MemoryModel, &.{ 0, 1 });
    const void_id = b.newId();
    const ptr = b.newId();
    try b.putString(&b.entry_points, .EntryPoint, &.{ 4, void_id }, "main", &.{ptr});
    try b.put(&b.execution_modes, .ExecutionMode, &.{ void_id, @backingInt(spec.ExecutionMode.LocalSize), 1, 2, 3 });
    try b.name(void_id, "v");
    try b.decorate(ptr, .BuiltIn, &.{@backingInt(spec.BuiltIn.Position)});
    try b.decorate(ptr, .Location, &.{1});
    try b.decorateMember(ptr, 2, .Offset, &.{16});
    try b.put(&b.globals, .TypeVoid, &.{void_id});
    try b.put(&b.globals, .TypePointer, &.{ ptr, @backingInt(spec.StorageClass.Private), void_id });
    try b.put(&b.globals, .TypeImage, &.{ 7, void_id, 1, 0, 0, 0, 2, @backingInt(spec.ImageFormat.R32f) });
    try b.put(&b.functions, .ImageSampleExplicitLod, &.{ void_id, 8, 9, 10, @backingInt(spec.ImageOperands.Lod) | @backingInt(spec.ImageOperands.ConstOffset), 11, 12 });
    try b.put(&b.functions, .ImageRead, &.{ void_id, 8, 9, 10, 0 });
    try b.put(&b.functions, .ImageSampleImplicitLod, &.{ void_id, 8, 9, 10, @backingInt(spec.ImageOperands.ConstOffset), 11 });
    try b.put(&b.functions, .ExtInst, &.{ void_id, 8, 1, @backingInt(spec.Glsl.FAbs), 9 });
    try b.put(&b.functions, .ConstantComposite, &.{ void_id, 5, 6, 7 });
    try b.put(&b.functions, .Return, &.{});
    const text = try disassemble(arena.allocator(), try b.finish());
    try std.testing.expectEqualStrings(
        \\; SPIR-V 1.3, bound 3
        \\OpCapability Shader
        \\OpMemoryModel Logical GLSL450
        \\OpEntryPoint Fragment %1 "main" %2
        \\OpExecutionMode %1 LocalSize 1 2 3
        \\OpName %1 "v"
        \\OpDecorate %2 BuiltIn Position
        \\OpDecorate %2 Location 1
        \\OpMemberDecorate %2 2 Offset 16
        \\%1 = OpTypeVoid
        \\%2 = OpTypePointer Private %1
        \\%7 = OpTypeImage %1 1 0 0 0 2 R32f
        \\%8 = OpImageSampleExplicitLod %1 %9 %10 Lod|ConstOffset %11 %12
        \\%8 = OpImageRead %1 %9 %10 None
        \\%8 = OpImageSampleImplicitLod %1 %9 %10 ConstOffset %11
        \\%8 = OpExtInst %1 %1 FAbs %9
        \\%5 = OpConstantComposite %1 %6 %7
        \\OpReturn
        \\
    , text);
}

test "disassemble reports a malformed module and a failed allocation" {
    try std.testing.expectError(error.BadHeader, disassemble(std.testing.allocator, &.{ 1, 2, 3 }));
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = 0 });
    try std.testing.expectError(error.OutOfMemory, disassemble(failing.allocator(), &.{ 0x07230203, 0x00010300, 0, 1, 0 }));
}
