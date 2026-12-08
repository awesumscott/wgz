//! A self-check of occlusion queries that every target runs the same way (docs/design/native-features.md, N10): one render pass
//! over a depth buffer draws a full-target triangle at depth 0.5, then brackets a triangle behind it (0.75) with query 0 and one in
//! front of it (0.25) with query 1. The covered draw must resolve to zero and the uncovered one to nonzero. The native tests poll
//! for the result; the web demo logs it from the map callback, which web-smoke reads.
const std = @import("std");
const gpu = @import("gpu.zig");
const wgz_shaders = @import("wgz_shaders");

const query_count = 2;
const result_bytes = query_count * 8;
/// The target's edge, in texels.
const size = 4;

/// What one run resolved.
pub const Verdict = struct {
    /// Query 0: the draw behind the depth buffer.
    covered: u64,
    /// Query 1: the draw in front of it.
    visible: u64,

    /// Whether the covered draw passed nothing and the visible one something.
    pub fn ok(self: Verdict) bool {
        return self.covered == 0 and self.visible != 0;
    }
};

/// One run. It must not move between `start` and its result (the map callback points into it).
pub const OcclusionCheck = struct {
    queries: gpu.QuerySet,
    resolve: gpu.Buffer,
    read: gpu.Buffer,
    color: gpu.Texture,
    depth: gpu.Texture,
    done: std.atomic.Value(bool) = .init(false),
    /// Covered nonzero and visible zero: what a failed map leaves, which is not `ok`.
    verdict: Verdict = .{ .covered = 1, .visible = 0 },
    /// Called with the run when its result has arrived (from the map callback).
    on_done: ?*const fn (*OcclusionCheck) void = null,

    /// Records and submits the run, and starts reading it back.
    pub fn start(self: *OcclusionCheck, device: gpu.Device, queue: gpu.Queue, on_done: ?*const fn (*OcclusionCheck) void) gpu.Error!void {
        const queries = try device.createQuerySet(.{ .label = "occlusion check", .type = .occlusion, .count = query_count });
        errdefer queries.deinit();
        const resolve = try device.createBuffer(.{ .label = "occlusion check resolve", .size = result_bytes, .usage = .{ .query_resolve = true, .copy_src = true } });
        errdefer resolve.deinit();
        const read = try device.createBuffer(.{ .label = "occlusion check read", .size = result_bytes, .usage = .{ .map_read = true, .copy_dst = true } });
        errdefer read.deinit();
        const extent: gpu.Extent3D = .{ .width = size, .height = size };
        const color = try device.createTexture(.{ .label = "occlusion check color", .size = extent, .format = .rgba8_unorm, .usage = .{ .render_attachment = true } });
        errdefer color.deinit();
        const depth = try device.createTexture(.{ .label = "occlusion check depth", .size = extent, .format = .depth32_float, .usage = .{ .render_attachment = true } });
        errdefer depth.deinit();
        self.* = .{ .queries = queries, .resolve = resolve, .read = read, .color = color, .depth = depth, .on_done = on_done };

        const color_view = try color.createView(.{});
        defer color_view.deinit();
        const depth_view = try depth.createView(.{});
        defer depth_view.deinit();
        const module = try device.createShaderModule(.{ .code = wgz_shaders.occlusion_depth, .label = "occlusion check" });
        defer module.deinit();
        const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
        const pipe = try device.createRenderPipeline(.{
            .vertex = .{ .module = module, .entry_point = "vs" },
            .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
            .depth_stencil = .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .less },
        });
        defer pipe.deinit();

        const enc = try device.createCommandEncoder(null);
        defer enc.deinit();
        const attachments = [_]gpu.RenderPassColorAttachment{.clear(color_view, .{ .a = 1 })};
        const pass = try enc.beginRenderPass(.{
            .color_attachments = &attachments,
            .depth_stencil = .{ .view = depth_view, .depth_clear_value = 1.0, .depth_store_op = .discard },
            .occlusion_query_set = queries,
        });
        pass.setPipeline(pipe);
        // The shader's depth is the first instance over 4.
        pass.draw(3, 1, 0, 2);
        pass.beginOcclusionQuery(0);
        pass.draw(3, 1, 0, 3);
        pass.endOcclusionQuery();
        pass.beginOcclusionQuery(1);
        pass.draw(3, 1, 0, 1);
        pass.endOcclusionQuery();
        pass.end();
        pass.deinit();
        enc.resolveQuerySet(queries, 0, query_count, resolve, 0);
        enc.copyBufferToBuffer(resolve, 0, read, 0, result_bytes);
        const cb = try enc.finish();
        defer cb.deinit();
        queue.submit(&.{cb});
        read.mapAsync(.{ .read = true }, 0, result_bytes, onMap, self);
    }

    /// Reads the two queries; a failed map leaves the failing verdict.
    fn onMap(status: gpu.MapStatus, ctx: ?*anyopaque) void {
        const self: *OcclusionCheck = @ptrCast(@alignCast(ctx.?));
        if (status == .success) if (self.read.mappedRange(u64, 0, query_count)) |q| {
            self.verdict = .{ .covered = q[0], .visible = q[1] };
            self.read.unmap();
        };
        self.done.store(true, .release);
        if (self.on_done) |f| f(self);
    }

    /// The verdict once the readback has arrived, null while it is on its way.
    pub fn result(self: *const OcclusionCheck) ?Verdict {
        return if (self.done.load(.acquire)) self.verdict else null;
    }

    /// Releases the run. Native: call it once the result has arrived (a pending map would call into freed memory).
    pub fn deinit(self: *OcclusionCheck) void {
        self.depth.deinit();
        self.color.deinit();
        self.read.deinit();
        self.resolve.deinit();
        self.queries.deinit();
    }
};
