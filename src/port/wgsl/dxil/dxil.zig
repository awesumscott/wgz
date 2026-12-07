//! The DXIL emitter (docs/design/d3d12-backend.md, "Shaders"). Test root for the files under `dxil/`.

/// The LLVM bitstream writer and the tree of blocks, abbreviations and records.
pub const bitcode = @import("bitcode.zig");
/// The reader of that tree.
pub const reader = @import("reader.zig");
/// A dump of the tree with LLVM 3.7's names.
pub const dis = @import("dis.zig");
/// The DXBC container, its `DXIL` part and the validator hash.
pub const container = @import("container.zig");
/// Hand-built containers.
pub const samples = @import("samples.zig");
/// The in-memory LLVM module and its bitcode writer.
pub const llvm = @import("llvm.zig");
/// The module of a stream `llvm.write` wrote.
pub const decode = @import("decode.zig");
/// A text listing of a module.
pub const text = @import("text.zig");
/// Entry-point signatures: the `ISG1`, `OSG1` and `PSV0` parts.
pub const signature = @import("signature.zig");
/// The binding model's registers and `PSV0`'s resource bindings.
pub const resources = @import("resources.zig");
/// The emitter's invariants, checked on a decoded module.
pub const check = @import("check.zig");
/// Golden listings.
pub const golden = @import("golden.zig");
const emit_mod = @import("emit.zig");
/// Emission options.
pub const Options = emit_mod.Options;
/// One entry point's container.
pub const Entry = emit_mod.Entry;
/// The system constants an entry point reads.
pub const System = emit_mod.System;
/// The containers of a module.
pub const Output = emit_mod.Output;
/// What `emit` can fail with.
pub const Error = emit_mod.Error;
/// Emits an IR module as DXIL containers, one per entry point.
pub const emit = emit_mod.emit;

test {
    _ = bitcode;
    _ = reader;
    _ = dis;
    _ = container;
    _ = samples;
    _ = llvm;
    _ = decode;
    _ = text;
    _ = signature;
    _ = resources;
    _ = check;
    _ = emit_mod;
    _ = @import("emit_tests.zig");
    _ = @import("golden_tests.zig");
}
