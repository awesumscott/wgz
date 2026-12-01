//! A package holding two shader sets for the fixture, which names them through this dependency (`dependency` lazy paths and this
//! builder's own `src_path`s), so sets are keyed by the file they resolve to, not by how the path prints.
const std = @import("std");

/// Nothing to build: the fixture only takes paths into this package.
pub fn build(_: *std.Build) void {}
