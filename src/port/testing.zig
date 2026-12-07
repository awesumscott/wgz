//! Test builds only (`port.testing`): entry points for suites outside the port that run wgz's wrappers on it, to reach what no
//! real test device offers. Neutral: the backend's fake is chosen and configured behind `hal`.
const std = @import("std");
const c = @import("c");
const hal = @import("hal.zig");
const object = @import("object.zig");
const Instance = @import("instance.zig").Instance;

/// A new instance on the Vulkan fake, whose one adapter has every feature the backend reports: the texture format tiers and
/// `timestamp_query_inside_passes` among them (`hal.Source.everyFeature`). It restarts the fake, so one such instance is in use
/// at a time. Released with `wgpuInstanceRelease`, as any instance.
pub fn fakeInstance() std.mem.Allocator.Error!c.WGPUInstance {
    return object.handleOf(c.WGPUInstance, try Instance.create(std.heap.page_allocator, true, hal.Source.everyFeature(), .{}));
}
