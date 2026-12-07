//! The DXIL emitter's foundations (docs/design/d3d12-backend.md, "Shaders"). Test root for the files under `dxil/`.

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

test {
    _ = bitcode;
    _ = reader;
    _ = dis;
    _ = container;
    _ = samples;
}
