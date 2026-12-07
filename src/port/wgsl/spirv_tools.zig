//! SPIRV-Tools' validator, disassembler and assembler, through its C API (`libspirv.h`, translated as `spirv_tools_c`), for wgz's
//! own dev steps (docs/design/spirv-emitter.md, "Validating the output"). Only modules linked with the SPIRV-Tools library built by
//! wgz's `build.zig` import this file; the wgz module never does.
const std = @import("std");
const c = @import("spirv_tools_c");

const Allocator = std.mem.Allocator;

/// What SPIRV-Tools reported about a module or a text: its message and the position it names.
pub const Diagnostic = struct {
    /// The message, owned by the allocator passed to the call that made it.
    text: []u8,
    /// Zero-based line and column in assembly text; zero for a binary.
    line: usize,
    column: usize,
    /// The word index for a binary (where the validator or the parser stopped).
    index: usize,

    /// Frees `text`.
    pub fn deinit(d: Diagnostic, gpa: Allocator) void {
        gpa.free(d.text);
    }
};

/// The environment `validate` judges a module in.
pub const Env = enum {
    /// Vulkan 1.3, which the port targets.
    vulkan_1_3,
    /// Vulkan 1.1, which the port's 1.1 path targets with the emitter's `vulkan_1_1` modules.
    vulkan_1_1,
    /// SPIR-V 1.3 without an API's rules: for modules with `Linkage` and no entry point, which Vulkan forbids, so the bodies of
    /// functions no entry point reaches can still be validated.
    universal_1_3,
};

/// How `validate` judges a module.
pub const ValidateOptions = struct {
    env: Env = .vulkan_1_3,
    /// Lay out uniform buffers by the storage-buffer rules, as the port's devices do (`uniformBufferStandardLayout`).
    uniform_buffer_standard_layout: bool = true,
};

/// Why `assemble` or `disassemble` produced nothing.
pub const Error = error{
    /// SPIRV-Tools refused the input; the `Diagnostic` says why.
    Invalid,
} || Allocator.Error;

/// Copies SPIRV-Tools' diagnostic into `gpa`, and destroys it.
fn take(gpa: Allocator, d: c.spv_diagnostic) Allocator.Error!Diagnostic {
    defer c.spvDiagnosticDestroy(d);
    return .{
        .text = try gpa.dupe(u8, std.mem.span(d.*.@"error")),
        .line = d.*.position.line,
        .column = d.*.position.column,
        .index = d.*.position.index,
    };
}

/// Hands SPIRV-Tools' diagnostic `d` (non-null after a failed call) to `out`, or destroys it when there is none, and fails.
fn fail(gpa: Allocator, d: c.spv_diagnostic, out: ?*Diagnostic) Error {
    if (out) |o| {
        o.* = try take(gpa, d);
    } else c.spvDiagnosticDestroy(d);
    return error.Invalid;
}

/// spirv-val in `opts.env`: null when `words` are a valid module, else the first problem found.
pub fn validate(gpa: Allocator, words: []const u32, opts: ValidateOptions) Allocator.Error!?Diagnostic {
    const ctx = c.spvContextCreate(switch (opts.env) {
        .vulkan_1_3 => c.SPV_ENV_VULKAN_1_3,
        .vulkan_1_1 => c.SPV_ENV_VULKAN_1_1,
        .universal_1_3 => c.SPV_ENV_UNIVERSAL_1_3,
    });
    defer c.spvContextDestroy(ctx);
    const options = c.spvValidatorOptionsCreate();
    defer c.spvValidatorOptionsDestroy(options);
    c.spvValidatorOptionsSetUniformBufferStandardLayout(options, opts.uniform_buffer_standard_layout);
    var binary: c.spv_const_binary_t = .{ .code = words.ptr, .wordCount = words.len };
    var d: c.spv_diagnostic = null;
    if (c.spvValidateWithOptions(ctx, options, &binary, &d) == c.SPV_SUCCESS) return null;
    return try take(gpa, d);
}

/// spirv-dis: the assembly text of `words`, with numeric ids and no header comment, allocated in `gpa`. When the words are not a
/// module, fails with `error.Invalid` and fills `diag` (if given).
pub fn disassemble(gpa: Allocator, words: []const u32, diag: ?*Diagnostic) Error![]u8 {
    const ctx = c.spvContextCreate(c.SPV_ENV_VULKAN_1_3);
    defer c.spvContextDestroy(ctx);
    var text: c.spv_text = null;
    var d: c.spv_diagnostic = null;
    if (c.spvBinaryToText(ctx, words.ptr, words.len, c.SPV_BINARY_TO_TEXT_OPTION_NO_HEADER, &text, &d) != c.SPV_SUCCESS) return fail(gpa, d, diag);
    defer c.spvTextDestroy(text);
    return gpa.dupe(u8, text.*.str[0..text.*.length]);
}

/// spirv-as: the words of assembly `text` as SPIR-V 1.3 (the version the emitter writes), keeping numeric ids as written,
/// allocated in `gpa`. When the text does not assemble, fails with `error.Invalid` and fills `diag` (if given).
pub fn assemble(gpa: Allocator, text: []const u8, diag: ?*Diagnostic) Error![]u32 {
    const ctx = c.spvContextCreate(c.SPV_ENV_UNIVERSAL_1_3);
    defer c.spvContextDestroy(ctx);
    var binary: c.spv_binary = null;
    var d: c.spv_diagnostic = null;
    if (c.spvTextToBinaryWithOptions(ctx, text.ptr, text.len, c.SPV_TEXT_TO_BINARY_OPTION_PRESERVE_NUMERIC_IDS, &binary, &d) != c.SPV_SUCCESS) return fail(gpa, d, diag);
    defer c.spvBinaryDestroy(binary);
    return gpa.dupe(u32, binary.*.code[0..binary.*.wordCount]);
}
