//! The subset of the SPIR-V grammar the emitter uses, written by hand (docs/design/spirv-emitter.md, "Emitter"). A test checks every
//! name and value against SPIRV-Headers' grammar JSON, which only wgz's own tests fetch (the `spirv_grammar` module), so consumer
//! builds never see SPIRV-Headers. Field names are the grammar's own spelling (an `Op` loses its `Op` prefix).
const std = @import("std");

/// The instructions the emitter writes (and `reader.zig` decodes), named as in the grammar without the `Op` prefix.
pub const Op = enum(u16) {
    Name = 5,
    MemberName = 6,
    Extension = 10,
    ExtInstImport = 11,
    ExtInst = 12,
    MemoryModel = 14,
    EntryPoint = 15,
    ExecutionMode = 16,
    Capability = 17,
    TypeVoid = 19,
    TypeBool = 20,
    TypeInt = 21,
    TypeFloat = 22,
    TypeVector = 23,
    TypeMatrix = 24,
    TypeImage = 25,
    TypeSampler = 26,
    TypeSampledImage = 27,
    TypeArray = 28,
    TypeRuntimeArray = 29,
    TypeStruct = 30,
    TypePointer = 32,
    TypeFunction = 33,
    ConstantTrue = 41,
    ConstantFalse = 42,
    Constant = 43,
    ConstantComposite = 44,
    ConstantNull = 46,
    Function = 54,
    FunctionParameter = 55,
    FunctionEnd = 56,
    FunctionCall = 57,
    Variable = 59,
    Load = 61,
    Store = 62,
    AccessChain = 65,
    ArrayLength = 68,
    Decorate = 71,
    MemberDecorate = 72,
    VectorExtractDynamic = 77,
    VectorShuffle = 79,
    CompositeConstruct = 80,
    CompositeExtract = 81,
    SampledImage = 86,
    ImageSampleImplicitLod = 87,
    ImageSampleExplicitLod = 88,
    ImageFetch = 95,
    ImageRead = 98,
    ImageWrite = 99,
    ImageQuerySizeLod = 103,
    ImageQuerySize = 104,
    ImageQueryLevels = 106,
    ConvertFToU = 109,
    ConvertFToS = 110,
    ConvertSToF = 111,
    ConvertUToF = 112,
    UConvert = 113,
    SConvert = 114,
    FConvert = 115,
    Bitcast = 124,
    SNegate = 126,
    FNegate = 127,
    IAdd = 128,
    FAdd = 129,
    ISub = 130,
    FSub = 131,
    IMul = 132,
    FMul = 133,
    UDiv = 134,
    SDiv = 135,
    FDiv = 136,
    UMod = 137,
    SRem = 138,
    FRem = 140,
    VectorTimesMatrix = 144,
    MatrixTimesScalar = 143,
    MatrixTimesVector = 145,
    MatrixTimesMatrix = 146,
    Dot = 148,
    All = 155,
    LogicalEqual = 164,
    LogicalNotEqual = 165,
    LogicalOr = 166,
    LogicalAnd = 167,
    LogicalNot = 168,
    Select = 169,
    IEqual = 170,
    INotEqual = 171,
    UGreaterThan = 172,
    SGreaterThan = 173,
    UGreaterThanEqual = 174,
    SGreaterThanEqual = 175,
    ULessThan = 176,
    SLessThan = 177,
    ULessThanEqual = 178,
    SLessThanEqual = 179,
    FOrdEqual = 180,
    FUnordNotEqual = 183,
    FOrdLessThan = 184,
    FOrdGreaterThan = 186,
    FOrdLessThanEqual = 188,
    FOrdGreaterThanEqual = 190,
    ShiftRightLogical = 194,
    ShiftRightArithmetic = 195,
    ShiftLeftLogical = 196,
    BitwiseOr = 197,
    BitwiseXor = 198,
    BitwiseAnd = 199,
    Not = 200,
    Fwidth = 209,
    ControlBarrier = 224,
    Phi = 245,
    LoopMerge = 246,
    SelectionMerge = 247,
    Label = 248,
    Branch = 249,
    BranchConditional = 250,
    Return = 253,
    ReturnValue = 254,
    Kill = 252,
    Unreachable = 255,
    DemoteToHelperInvocation = 5380,
    AtomicLoad = 227,
    AtomicStore = 228,
    AtomicExchange = 229,
    AtomicCompareExchange = 230,
    AtomicIAdd = 234,
    AtomicISub = 235,
    AtomicSMin = 236,
    AtomicUMin = 237,
    AtomicSMax = 238,
    AtomicUMax = 239,
    AtomicAnd = 240,
    AtomicOr = 241,
    AtomicXor = 242,
    GroupNonUniformElect = 333,
    GroupNonUniformAll = 334,
    GroupNonUniformAny = 335,
    GroupNonUniformBroadcast = 337,
    GroupNonUniformBroadcastFirst = 338,
    GroupNonUniformBallot = 339,
    GroupNonUniformShuffle = 345,
    GroupNonUniformShuffleXor = 346,
    GroupNonUniformShuffleUp = 347,
    GroupNonUniformShuffleDown = 348,
    GroupNonUniformIAdd = 349,
    GroupNonUniformFAdd = 350,
    GroupNonUniformIMul = 351,
    GroupNonUniformFMul = 352,
    GroupNonUniformSMin = 353,
    GroupNonUniformUMin = 354,
    GroupNonUniformFMin = 355,
    GroupNonUniformSMax = 356,
    GroupNonUniformUMax = 357,
    GroupNonUniformFMax = 358,
    GroupNonUniformBitwiseAnd = 359,
    GroupNonUniformBitwiseOr = 360,
    GroupNonUniformBitwiseXor = 361,
    GroupNonUniformQuadBroadcast = 365,
    GroupNonUniformQuadSwap = 366,
};

/// Capabilities the emitter declares.
pub const Capability = enum(u32) {
    Shader = 1,
    Linkage = 5,
    Float16 = 9,
    Int64 = 11,
    Int64Atomics = 12,
    ClipDistance = 32,
    ImageQuery = 50,
    SampleRateShading = 35,
    StorageImageExtendedFormats = 49,
    StorageImageWriteWithoutFormat = 56,
    DemoteToHelperInvocation = 5379,
    ShaderNonUniform = 5301,
    SampledImageArrayNonUniformIndexing = 5307,
    StorageBuffer16BitAccess = 4433,
    UniformAndStorageBuffer16BitAccess = 4434,
    StorageInputOutput16 = 4436,
    GroupNonUniform = 61,
    GroupNonUniformVote = 62,
    GroupNonUniformArithmetic = 63,
    GroupNonUniformBallot = 64,
    GroupNonUniformShuffle = 65,
    GroupNonUniformShuffleRelative = 66,
    GroupNonUniformQuad = 68,
};

/// The addressing model of `OpMemoryModel`.
pub const AddressingModel = enum(u32) {
    Logical = 0,
};

/// The memory model of `OpMemoryModel`.
pub const MemoryModel = enum(u32) {
    GLSL450 = 1,
};

/// Storage classes of pointers and variables.
pub const StorageClass = enum(u32) {
    UniformConstant = 0,
    Input = 1,
    Uniform = 2,
    Output = 3,
    Workgroup = 4,
    Private = 6,
    Function = 7,
    PushConstant = 9,
    StorageBuffer = 12,
};

/// Decorations the emitter applies.
pub const Decoration = enum(u32) {
    Block = 2,
    ColMajor = 5,
    ArrayStride = 6,
    MatrixStride = 7,
    BuiltIn = 11,
    NoPerspective = 13,
    Flat = 14,
    Centroid = 16,
    Sample = 17,
    Invariant = 18,
    NonWritable = 24,
    NonReadable = 25,
    Location = 30,
    Index = 32,
    Binding = 33,
    DescriptorSet = 34,
    Offset = 35,
    NonUniform = 5300,
};

/// Built-in values (operand of `Decoration.BuiltIn`).
pub const BuiltIn = enum(u32) {
    Position = 0,
    ClipDistance = 3,
    VertexIndex = 42,
    InstanceIndex = 43,
    FrontFacing = 17,
    FragCoord = 15,
    FragDepth = 22,
    SampleId = 18,
    SampleMask = 20,
    LocalInvocationId = 27,
    LocalInvocationIndex = 29,
    GlobalInvocationId = 28,
    WorkgroupId = 26,
    NumWorkgroups = 24,
    SubgroupSize = 36,
    SubgroupLocalInvocationId = 41,
};

/// The group operation of a non-uniform arithmetic instruction.
pub const GroupOperation = enum(u32) {
    Reduce = 0,
    InclusiveScan = 1,
    ExclusiveScan = 2,
};

/// Pipeline stage of an entry point.
pub const ExecutionModel = enum(u32) {
    Vertex = 0,
    Fragment = 4,
    GLCompute = 5,
};

/// Execution modes the emitter sets.
pub const ExecutionMode = enum(u32) {
    OriginUpperLeft = 7,
    DepthReplacing = 12,
    LocalSize = 17,
};

/// Image dimensionality (`OpTypeImage`); only 2D textures exist in the front end.
pub const Dim = enum(u32) {
    @"2D" = 1,
};

/// Storage image texel formats.
pub const ImageFormat = enum(u32) {
    Unknown = 0,
    Rgba32f = 1,
    Rgba16f = 2,
    R32f = 3,
    Rgba8 = 4,
    Rgba8Snorm = 5,
    Rg32f = 6,
    Rg16f = 7,
    R11fG11fB10f = 8,
    R16f = 9,
    Rgba16 = 10,
    Rgb10A2 = 11,
    Rg16 = 12,
    Rg8 = 13,
    R16 = 14,
    R8 = 15,
    Rgba16Snorm = 16,
    Rg16Snorm = 17,
    Rg8Snorm = 18,
    R16Snorm = 19,
    R8Snorm = 20,
    Rgba32i = 21,
    Rgba16i = 22,
    Rgba8i = 23,
    R32i = 24,
    Rg32i = 25,
    Rg16i = 26,
    Rg8i = 27,
    R16i = 28,
    R8i = 29,
    Rgba32ui = 30,
    Rgba16ui = 31,
    Rgba8ui = 32,
    R32ui = 33,
    Rgb10a2ui = 34,
    Rg32ui = 35,
    Rg16ui = 36,
    Rg8ui = 37,
    R16ui = 38,
    R8ui = 39,
};

/// Image operand mask bits (a bit mask, not a value enumeration).
pub const ImageOperands = enum(u32) {
    None = 0,
    Lod = 2,
    ConstOffset = 8,
};

/// `GLSL.std.450` extended instruction numbers.
pub const Glsl = enum(u32) {
    FAbs = 4,
    SAbs = 5,
    Atan2 = 25,
    Cos = 14,
    Cosh = 20,
    Sin = 13,
    Exp = 27,
    Log = 28,
    Pow = 26,
    Sqrt = 31,
    InverseSqrt = 32,
    Floor = 8,
    Fract = 10,
    RoundEven = 2,
    FMin = 37,
    UMin = 38,
    SMin = 39,
    FMax = 40,
    UMax = 41,
    SMax = 42,
    FClamp = 43,
    FMix = 46,
    SmoothStep = 49,
    Step = 48,
    Cross = 68,
    Length = 66,
    Normalize = 69,
    Reflect = 71,
};

const grammar = @import("spirv_grammar");

fn jsonValue(v: std.json.Value) !u32 {
    return switch (v) {
        .integer => |i| @intCast(i),
        .string => |s| try std.fmt.parseInt(u32, s[2..], 16),
        else => error.BadGrammar,
    };
}

/// The names (aliases included) and values of one grammar list: `instructions` (`opname`/`opcode`) or an enumeration.
fn grammarTable(arena: std.mem.Allocator, items: []const std.json.Value, name_key: []const u8, value_key: []const u8) !std.StringHashMap(u32) {
    var map: std.StringHashMap(u32) = .init(arena);
    for (items) |item| {
        const value = try jsonValue(item.object.get(value_key).?);
        try map.put(item.object.get(name_key).?.string, value);
        if (item.object.get("aliases")) |aliases| for (aliases.array.items) |a| try map.put(a.string, value);
    }
    return map;
}

fn checkEnum(comptime E: type, comptime prefix: []const u8, table: std.StringHashMap(u32)) !void {
    inline for (comptime std.enums.values(E)) |v| {
        const want = table.get(prefix ++ @tagName(v)) orelse {
            std.debug.print("{s}.{s}: not in the grammar\n", .{ @typeName(E), @tagName(v) });
            return error.NotInGrammar;
        };
        if (want != @backingInt(v)) {
            std.debug.print("{s}.{s} = {d}, the grammar says {d}\n", .{ @typeName(E), @tagName(v), @backingInt(v), want });
            return error.WrongValue;
        }
    }
}

test "every enumerant of the subset has the name and value of SPIRV-Headers' grammar" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const core = try std.json.parseFromSliceLeaky(std.json.Value, arena, grammar.core, .{});
    try checkEnum(Op, "Op", try grammarTable(arena, core.object.get("instructions").?.array.items, "opname", "opcode"));
    inline for (.{ Capability, AddressingModel, MemoryModel, StorageClass, Decoration, BuiltIn, ExecutionModel, ExecutionMode, Dim, ImageFormat, ImageOperands, GroupOperation }) |E| {
        const kinds = core.object.get("operand_kinds").?.array.items;
        const kind = for (kinds) |k| {
            if (std.mem.eql(u8, k.object.get("kind").?.string, @typeName(E)[std.mem.lastIndexOfScalar(u8, @typeName(E), '.').? + 1 ..])) break k;
        } else return error.NoSuchKind;
        try checkEnum(E, "", try grammarTable(arena, kind.object.get("enumerants").?.array.items, "enumerant", "value"));
    }
    const glsl = try std.json.parseFromSliceLeaky(std.json.Value, arena, grammar.glsl, .{});
    try checkEnum(Glsl, "", try grammarTable(arena, glsl.object.get("instructions").?.array.items, "opname", "opcode"));
}

test "the grammar check notices a wrong value and a missing name" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const E = enum(u32) { Shader = 1, Bogus = 3 };
    var table = try grammarTable(arena, &.{}, "n", "v");
    try table.put("Shader", 2);
    try std.testing.expectError(error.WrongValue, checkEnum(E, "", table));
    try table.put("Shader", 1);
    try std.testing.expectError(error.NotInGrammar, checkEnum(E, "", table));
}
