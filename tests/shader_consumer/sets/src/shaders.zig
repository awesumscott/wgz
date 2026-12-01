//! A set at the same sub path as the fixture's own set, in another package.

/// The set's only shader.
pub const from_sets = "@compute @workgroup_size(2) fn main() {}";
