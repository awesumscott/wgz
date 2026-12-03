//! The SPIR-V emitter (docs/design/spirv-emitter.md). Test root for the files under `spirv/`.
const emit_mod = @import("emit.zig");

/// The subset of the SPIR-V grammar the emitter uses.
pub const spec = @import("spec.zig");
/// The binary builder: ids, sections and instruction encoding.
pub const builder = @import("builder.zig");
/// An instruction iterator over a module's words.
pub const reader = @import("reader.zig");
/// A structural check of the types of a module's instructions.
pub const check = @import("check.zig");
/// A disassembler for the subset the emitter writes.
pub const dis = @import("dis.zig");
/// Programs the accept cases do not reach, for the naga runner and the goldens.
pub const samples = @import("samples.zig");
/// Reflection of the entry points.
pub const reflect = @import("reflect.zig");
/// Golden disassemblies.
pub const golden = @import("golden.zig");
/// Emission options.
pub const Options = emit_mod.Options;
/// A finished module.
pub const Output = emit_mod.Output;
/// What `emit` can fail with.
pub const Error = emit_mod.Error;
/// Emits an IR module as SPIR-V 1.3.
pub const emit = emit_mod.emit;

test {
    _ = spec;
    _ = builder;
    _ = reader;
    _ = dis;
    _ = check;
    _ = samples;
    _ = reflect;
    _ = @import("reflect_tests.zig");
    _ = emit_mod;
    _ = @import("emit_tests.zig");
    _ = @import("golden_tests.zig");
}
