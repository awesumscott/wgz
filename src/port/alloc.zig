//! The device-memory sub-allocator: pure bookkeeping over a `Backend` that makes and frees whole blocks of device memory, so it
//! is tested without a driver (`docs/design/vulkan-backend.md`, "Memory"; `docs/design/d3d12-backend.md`, "Memory"). A library the
//! backends call, not something the core sees. Its free list also hands out ranges of a fixed heap (`Ranges`, descriptors).
//!
//! - Pools are keyed by `(memory type, category)`. The categories are the backend's: Vulkan's are linear and optimal resources,
//!   so `bufferImageGranularity` never applies; D3D12's are buffers, textures and render-or-depth textures, heap tier 1's
//!   separation.
//! - Blocks are 32 MiB, or heap size / 8 when that is smaller. Each has an offset-ordered first-fit free list with coalescing.
//! - Requests of 8 MiB or more, larger than a block, or that prefer a dedicated allocation get their own memory.
//! - An empty block is freed unless it is the last one of its pool (Android drivers may allow only 4096 allocations in all).
//! - Host-visible blocks are mapped by the backend when made and stay mapped; an allocation carries its pointer.
const std = @import("std");
const hal = @import("hal.zig");

const Gpa = std.mem.Allocator;

/// A block of this size is made when no block of the pool fits a request (less when the heap is small).
pub const block_size: u64 = 32 << 20;
/// A request of at least this many bytes gets its own memory.
pub const dedicated_threshold: u64 = 8 << 20;

/// What the sub-allocator can fail with: the backend's errors, or host memory for its own lists.
pub const Error = hal.Error;

/// A kind of resource whose memory the backend keeps apart from the other kinds, as the backend numbers them.
pub const Category = u8;

/// One block of device memory as the backend made it.
pub const Memory = struct {
    /// The backend's handle of the block (a `VkDeviceMemory`'s bits, see `vk.handleBits`).
    handle: u64,
    /// The whole block mapped, or null when the memory type is not host-visible.
    mapped: ?[*]u8 = null,
};

/// Makes and frees blocks of device memory.
pub const Backend = struct {
    ctx: *anyopaque,
    /// A block of `size` bytes from `memory_type` for resources of `category`. `dedicated` is the bits of the resource the block
    /// is for when the allocation is dedicated (Vulkan chains `VkMemoryDedicatedAllocateInfo` for it), else 0.
    allocate: *const fn (ctx: *anyopaque, memory_type: u32, size: u64, dedicated: u64, category: Category) Error!Memory,
    free: *const fn (ctx: *anyopaque, memory: Memory) void,
};

/// What a resource needs.
pub const Request = struct {
    size: u64,
    alignment: u64,
    memory_type: u32,
    category: Category,
    /// `VkMemoryDedicatedRequirements.prefersDedicatedAllocation` (or requires).
    prefers_dedicated: bool = false,
    /// The bits of the resource, for the dedicated allocation to name. Meaningful only when the allocation is dedicated.
    resource: u64 = 0,
};

const Range = struct {
    offset: u64,
    size: u64,
};

const Block = struct {
    memory: Memory,
    size: u64,
    dedicated: bool,
    /// Offset-ordered, never adjacent (coalesced).
    free: std.ArrayList(Range) = .empty,
    /// Live allocations in this block.
    live: u32 = 0,
};

const Pool = struct {
    memory_type: u32,
    category: Category,
    blocks: std.ArrayList(*Block) = .empty,
};

/// A piece of device memory. Give it back with `Allocator.free`.
pub const Allocation = struct {
    /// The backend's handle of its block.
    memory: u64,
    offset: u64,
    size: u64,
    /// The start of the allocation in the block's mapping, null when the memory is not host-visible.
    mapped: ?[*]u8,
    /// Whether the allocation is a whole block of its own.
    dedicated: bool,
    /// The size of its block, which a flush or invalidate of a non-coherent range must not run past.
    block_size: u64,
    block: *Block,
    pool: *Pool,
};

/// The sub-allocator of one device.
pub const Allocator = struct {
    gpa: Gpa,
    backend: Backend,
    /// Heap size of each memory type, to size blocks.
    heap_sizes: []u64,
    pools: std.ArrayList(*Pool) = .empty,

    /// A sub-allocator over `backend`. `type_heap_sizes[i]` is the size of the heap memory type `i` lives in.
    pub fn init(gpa: Gpa, backend: Backend, type_heap_sizes: []const u64) Gpa.Error!Allocator {
        return .{ .gpa = gpa, .backend = backend, .heap_sizes = try gpa.dupe(u64, type_heap_sizes) };
    }

    /// Frees every block still held (the caller has freed its allocations by now) and the bookkeeping.
    pub fn deinit(self: *Allocator) void {
        for (self.pools.items) |p| {
            for (p.blocks.items) |b| self.destroyBlock(b);
            p.blocks.deinit(self.gpa);
            self.gpa.destroy(p);
        }
        self.pools.deinit(self.gpa);
        self.gpa.free(self.heap_sizes);
    }

    /// The size of the blocks made for `memory_type`.
    pub fn blockSizeFor(self: *const Allocator, memory_type: u32) u64 {
        return @max(@min(block_size, self.heap_sizes[memory_type] / 8), 1);
    }

    fn destroyBlock(self: *Allocator, b: *Block) void {
        self.backend.free(self.backend.ctx, b.memory);
        b.free.deinit(self.gpa);
        self.gpa.destroy(b);
    }

    fn poolFor(self: *Allocator, memory_type: u32, category: Category) Error!*Pool {
        for (self.pools.items) |p| if (p.memory_type == memory_type and p.category == category) return p;
        const p = self.gpa.create(Pool) catch return error.OutOfHostMemory;
        p.* = .{ .memory_type = memory_type, .category = category };
        self.pools.append(self.gpa, p) catch {
            self.gpa.destroy(p);
            return error.OutOfHostMemory;
        };
        return p;
    }

    /// Memory for `req`: a range of a block of the pool, or a block of its own for large requests.
    pub fn alloc(self: *Allocator, req: Request) Error!Allocation {
        std.debug.assert(req.alignment != 0 and std.math.isPowerOfTwo(req.alignment));
        const p = try self.poolFor(req.memory_type, req.category);
        const size = @max(req.size, 1);
        const block_len = self.blockSizeFor(req.memory_type);
        if (req.prefers_dedicated or size >= dedicated_threshold or size > block_len) return self.dedicated(p, req, size);

        for (p.blocks.items) |b| {
            if (b.dedicated) continue;
            if (try carve(self.gpa, b, size, req.alignment)) |offset| return make(p, b, offset, size);
        }
        const b = try self.newBlock(p, req.memory_type, block_len, 0, false);
        const offset = (try carve(self.gpa, b, size, req.alignment)).?; // a fresh block holds any request up to its size
        return make(p, b, offset, size);
    }

    fn dedicated(self: *Allocator, p: *Pool, req: Request, size: u64) Error!Allocation {
        const b = try self.newBlock(p, req.memory_type, size, req.resource, true);
        b.live = 1;
        return make(p, b, 0, size);
    }

    fn newBlock(self: *Allocator, p: *Pool, memory_type: u32, size: u64, resource: u64, is_dedicated: bool) Error!*Block {
        const memory = try self.backend.allocate(self.backend.ctx, memory_type, size, if (is_dedicated) resource else 0, p.category);
        errdefer self.backend.free(self.backend.ctx, memory);
        const b = self.gpa.create(Block) catch return error.OutOfHostMemory;
        errdefer self.gpa.destroy(b);
        b.* = .{ .memory = memory, .size = size, .dedicated = is_dedicated };
        if (!is_dedicated) {
            b.free.ensureTotalCapacity(self.gpa, 2) catch return error.OutOfHostMemory;
            b.free.appendAssumeCapacity(.{ .offset = 0, .size = size });
        }
        errdefer b.free.deinit(self.gpa);
        p.blocks.append(self.gpa, b) catch return error.OutOfHostMemory;
        return b;
    }

    /// Gives `a` back. A block left empty is freed unless it is the last of its pool; a dedicated one always is.
    pub fn free(self: *Allocator, a: Allocation) void {
        const b = a.block;
        const p = a.pool;
        b.live -= 1;
        if (b.dedicated) return self.dropBlock(p, b);
        release(b, a.offset, a.size);
        if (b.live == 0 and self.blocksOf(p) > 1) self.dropBlock(p, b);
    }

    fn blocksOf(_: *Allocator, p: *Pool) usize {
        var n: usize = 0;
        for (p.blocks.items) |b| {
            if (!b.dedicated) n += 1;
        }
        return n;
    }

    fn dropBlock(self: *Allocator, p: *Pool, b: *Block) void {
        const i = std.mem.indexOfScalar(*Block, p.blocks.items, b).?;
        _ = p.blocks.orderedRemove(i);
        self.destroyBlock(b);
    }

    /// Blocks in the pool for `(memory_type, category)`, dedicated ones included.
    pub fn blockCount(self: *const Allocator, memory_type: u32, category: Category) usize {
        for (self.pools.items) |p| if (p.memory_type == memory_type and p.category == category) return p.blocks.items.len;
        return 0;
    }

    /// Bytes of the pool's blocks that are free.
    pub fn freeBytes(self: *const Allocator, memory_type: u32, category: Category) u64 {
        var n: u64 = 0;
        for (self.pools.items) |p| {
            if (p.memory_type != memory_type or p.category != category) continue;
            for (p.blocks.items) |b| {
                for (b.free.items) |r| n += r.size;
            }
        }
        return n;
    }
};

/// Ranges of one fixed heap, in its own units (D3D12: a shader-visible descriptor heap, in descriptors), from the same first-fit
/// free list as the blocks. The heap never grows: a request it has no room for is `PoolFull`.
pub const Ranges = struct {
    gpa: Gpa,
    block: Block,

    /// A heap of `size` units, all free.
    pub fn init(gpa: Gpa, size: u64) Gpa.Error!Ranges {
        var r: Ranges = .{ .gpa = gpa, .block = .{ .memory = .{ .handle = 0 }, .size = size, .dedicated = false } };
        try r.block.free.ensureTotalCapacity(gpa, 2);
        r.block.free.appendAssumeCapacity(.{ .offset = 0, .size = size });
        return r;
    }

    /// Frees the bookkeeping (the caller has freed its ranges, or does not care).
    pub fn deinit(self: *Ranges) void {
        self.block.free.deinit(self.gpa);
    }

    /// The first `count` free units at a multiple of `alignment` (a power of two), as the offset of the first.
    pub fn alloc(self: *Ranges, count: u64, alignment: u64) Error!u64 {
        std.debug.assert(count != 0 and alignment != 0 and std.math.isPowerOfTwo(alignment));
        return try carve(self.gpa, &self.block, count, alignment) orelse error.PoolFull;
    }

    /// Gives back the `count` units at `offset`, which `alloc` handed out.
    pub fn free(self: *Ranges, offset: u64, count: u64) void {
        self.block.live -= 1;
        release(&self.block, offset, count);
    }

    /// Units free in all.
    pub fn freeCount(self: *const Ranges) u64 {
        var n: u64 = 0;
        for (self.block.free.items) |r| n += r.size;
        return n;
    }
};

fn make(p: *Pool, b: *Block, offset: u64, size: u64) Allocation {
    return .{
        .memory = b.memory.handle,
        .offset = offset,
        .size = size,
        .mapped = if (b.memory.mapped) |m| m + @as(usize, @intCast(offset)) else null,
        .dedicated = b.dedicated,
        .block_size = b.size,
        .block = b,
        .pool = p,
    };
}

/// First fit: takes `size` bytes at `alignment` from `b`'s free list and returns the offset, or null when none fits. The free
/// list always has room for one more range per live allocation, so `release` cannot fail.
fn carve(gpa: Gpa, b: *Block, size: u64, alignment: u64) Error!?u64 {
    for (b.free.items, 0..) |r, i| {
        const at = std.mem.alignForward(u64, r.offset, alignment);
        if (at + size > r.offset + r.size) continue;
        b.free.ensureTotalCapacity(gpa, b.live + 2) catch return error.OutOfHostMemory;
        const before = at - r.offset;
        const after = r.offset + r.size - (at + size);
        if (before != 0 and after != 0) {
            b.free.items[i].size = before;
            b.free.insertAssumeCapacity(i + 1, .{ .offset = at + size, .size = after });
        } else if (before != 0) {
            b.free.items[i].size = before;
        } else if (after != 0) {
            b.free.items[i] = .{ .offset = at + size, .size = after };
        } else {
            _ = b.free.orderedRemove(i);
        }
        b.live += 1;
        return at;
    }
    return null;
}

/// Returns `[offset, offset + size)` to `b`'s free list, merging with free neighbours.
fn release(b: *Block, offset: u64, size: u64) void {
    var i: usize = 0;
    while (i < b.free.items.len and b.free.items[i].offset < offset) i += 1;
    const joins_prev = i > 0 and b.free.items[i - 1].offset + b.free.items[i - 1].size == offset;
    const joins_next = i < b.free.items.len and offset + size == b.free.items[i].offset;
    if (joins_prev and joins_next) {
        b.free.items[i - 1].size += size + b.free.items[i].size;
        _ = b.free.orderedRemove(i);
    } else if (joins_prev) {
        b.free.items[i - 1].size += size;
    } else if (joins_next) {
        b.free.items[i] = .{ .offset = offset, .size = size + b.free.items[i].size };
    } else {
        b.free.insertAssumeCapacity(i, .{ .offset = offset, .size = size });
    }
}

// ---------------------------------------------------------------- tests

const t = std.testing;

/// A backend that counts and can fail.
const Fake = struct {
    allocated: usize = 0,
    freed: usize = 0,
    last_type: u32 = 0,
    last_size: u64 = 0,
    last_dedicated: u64 = 0,
    last_category: Category = 0,
    fail: bool = false,
    /// Backing bytes of the blocks, so mapped pointers are real.
    storage: [4]u8 = undefined,
    map: bool = false,
    next: u64 = 1,

    fn backend(self: *Fake) Backend {
        return .{ .ctx = self, .allocate = allocate, .free = freeMemory };
    }

    fn allocate(ctx: *anyopaque, memory_type: u32, size: u64, dedicated_for: u64, category: Category) Error!Memory {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        if (self.fail) return error.OutOfDeviceMemory;
        self.allocated += 1;
        self.last_type = memory_type;
        self.last_size = size;
        self.last_dedicated = dedicated_for;
        self.last_category = category;
        self.next += 1;
        return .{ .handle = self.next - 1, .mapped = if (self.map) @as([*]u8, @ptrCast(&self.storage)) else null };
    }

    fn freeMemory(ctx: *anyopaque, _: Memory) void {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        self.freed += 1;
    }

    fn live(self: *const Fake) usize {
        return self.allocated - self.freed;
    }
};

const big_heap = [_]u64{ 1 << 30, 1 << 30 };
/// Vulkan's two categories, and a third as D3D12 has.
const linear: Category = 0;
const optimal: Category = 1;
const target: Category = 2;
/// Heaps of 16 MiB, whose blocks are 2 MiB: room to fill a block exactly without a dedicated request.
const small_heap = [_]u64{ 16 << 20, 16 << 20 };
const small_block: u64 = 2 << 20;

fn reqOf(size: u64) Request {
    return .{ .size = size, .alignment = 1, .memory_type = 0, .category = linear };
}

test "small requests share a block and are placed first fit at their alignment" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    const x = try a.alloc(reqOf(100));
    const y = try a.alloc(.{ .size = 10, .alignment = 64, .memory_type = 0, .category = linear });
    const z = try a.alloc(reqOf(5));
    try t.expectEqual(@as(usize, 1), f.allocated);
    try t.expectEqual(@as(u64, 0), x.offset);
    try t.expectEqual(@as(u64, 128), y.offset); // 100 rounded up to 64
    try t.expectEqual(@as(u64, 100), z.offset); // the gap before y is first fit
    try t.expectEqual(x.memory, y.memory);
    try t.expect(!x.dedicated);
    try t.expectEqual(block_size, f.last_size);
    a.free(x);
    a.free(y);
    a.free(z);
}

test "freeing coalesces neighbours so a large request reuses the space" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &small_heap);
    defer a.deinit();
    const x = try a.alloc(reqOf(512 << 10));
    const y = try a.alloc(reqOf(512 << 10));
    const z = try a.alloc(reqOf(512 << 10));
    const tail = try a.alloc(reqOf(small_block - 3 * (512 << 10)));
    try t.expectEqual(@as(u64, 0), a.freeBytes(0, linear));
    a.free(y);
    a.free(x); // joins the next free range
    a.free(z); // joins the range before it (x and y are free)
    try t.expectEqual(@as(u64, 3 * (512 << 10)), a.freeBytes(0, linear));
    const big = try a.alloc(reqOf(3 * (512 << 10)));
    try t.expectEqual(@as(u64, 0), big.offset);
    try t.expectEqual(@as(usize, 1), f.allocated);
    a.free(big);
    a.free(tail);
}

test "a freed range between live neighbours is reused, and a lone gap merges on either side" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    const w = try a.alloc(reqOf(10));
    const x = try a.alloc(reqOf(10));
    const y = try a.alloc(reqOf(10));
    const z = try a.alloc(reqOf(10));
    a.free(x); // a lone range
    a.free(z); // joins the end of the block ... which is also free: merged with the tail
    const again = try a.alloc(reqOf(10));
    try t.expectEqual(x.offset, again.offset);
    a.free(w);
    a.free(y);
    a.free(again);
}

test "the carve splits a range in two when the request sits in its middle" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    const x = try a.alloc(reqOf(1));
    const y = try a.alloc(.{ .size = 8, .alignment = 256, .memory_type = 0, .category = linear });
    const z = try a.alloc(reqOf(1)); // fits in the gap in front of y
    try t.expectEqual(@as(u64, 1), z.offset);
    try t.expectEqual(@as(u64, 256), y.offset);
    a.free(x);
    a.free(y);
    a.free(z);
}

test "a request that ends exactly where a free range ends leaves only the gap in front" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &small_heap);
    defer a.deinit();
    const fill = try a.alloc(reqOf(small_block - 100));
    const tail = try a.alloc(.{ .size = 64, .alignment = 64, .memory_type = 0, .category = linear });
    try t.expectEqual(small_block - 64, tail.offset);
    try t.expectEqual(@as(u64, 36), a.freeBytes(0, linear)); // the gap in front of the tail
    a.free(fill);
    a.free(tail);
}

test "requests of 8 MiB or more, larger than a block, or preferring it get their own memory" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    const just_under = try a.alloc(reqOf(dedicated_threshold - 1));
    try t.expect(!just_under.dedicated);
    const at = try a.alloc(.{ .size = dedicated_threshold, .alignment = 1, .memory_type = 0, .category = linear, .resource = 77 });
    try t.expect(at.dedicated);
    try t.expectEqual(@as(u64, 77), f.last_dedicated);
    try t.expectEqual(dedicated_threshold, f.last_size);
    const prefers = try a.alloc(.{ .size = 16, .alignment = 1, .memory_type = 0, .category = linear, .prefers_dedicated = true, .resource = 5 });
    try t.expect(prefers.dedicated);
    try t.expectEqual(@as(u64, 16), f.last_size);
    try t.expectEqual(@as(u64, 5), f.last_dedicated);
    const blocks = f.allocated;
    const normal = try a.alloc(reqOf(16));
    try t.expectEqual(blocks, f.allocated); // it shares the first block
    try t.expect(!normal.dedicated);
    // dedicated memory is freed at once, even though it is a pool's block
    const frees = f.freed;
    a.free(at);
    try t.expectEqual(frees + 1, f.freed);
    a.free(prefers);
    a.free(normal);
    a.free(just_under);
}

test "a request larger than a small heap's block is dedicated too" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &.{1 << 20}); // heap / 8 = 128 KiB blocks
    defer a.deinit();
    try t.expectEqual(@as(u64, 128 << 10), a.blockSizeFor(0));
    const small = try a.alloc(reqOf(1000));
    try t.expectEqual(@as(u64, 128 << 10), f.last_size);
    const large = try a.alloc(reqOf(200 << 10));
    try t.expect(large.dedicated);
    try t.expectEqual(@as(u64, 200 << 10), f.last_size);
    a.free(large);
    a.free(small);
}

test "an empty block is freed unless it is the last of its pool" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &small_heap);
    defer a.deinit();
    const fill = try a.alloc(reqOf(small_block - 100));
    const spill = try a.alloc(reqOf(200)); // does not fit the first block
    try t.expectEqual(@as(usize, 2), a.blockCount(0, linear));
    try t.expect(fill.memory != spill.memory);
    a.free(spill); // empty, but another block exists: freed
    try t.expectEqual(@as(usize, 1), a.blockCount(0, linear));
    try t.expectEqual(@as(usize, 1), f.freed);
    a.free(fill); // the last block stays
    try t.expectEqual(@as(usize, 1), a.blockCount(0, linear));
    try t.expectEqual(@as(usize, 1), f.freed);
    const again = try a.alloc(reqOf(50)); // reuses it without asking the driver
    try t.expectEqual(@as(usize, 2), f.allocated);
    a.free(again);
}

test "memory types and each of three categories live in separate pools, and the backend learns the category" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    const lin = try a.alloc(reqOf(10));
    const opt = try a.alloc(.{ .size = 10, .alignment = 1, .memory_type = 0, .category = optimal });
    try t.expectEqual(optimal, f.last_category);
    const tgt = try a.alloc(.{ .size = 10, .alignment = 1, .memory_type = 0, .category = target });
    try t.expectEqual(target, f.last_category);
    const other = try a.alloc(.{ .size = 10, .alignment = 1, .memory_type = 1, .category = linear });
    try t.expectEqual(linear, f.last_category);
    try t.expectEqual(@as(usize, 4), f.allocated);
    try t.expect(lin.memory != opt.memory and opt.memory != tgt.memory and tgt.memory != other.memory and lin.memory != tgt.memory);
    try t.expectEqual(@as(u32, 1), f.last_type);
    // the next of each category shares its category's block
    const tgt2 = try a.alloc(.{ .size = 10, .alignment = 1, .memory_type = 0, .category = target });
    try t.expectEqual(tgt.memory, tgt2.memory);
    try t.expectEqual(@as(usize, 4), f.allocated);
    for ([_]Category{ linear, optimal, target }) |cat| try t.expectEqual(@as(usize, 1), a.blockCount(0, cat));
    try t.expectEqual(@as(usize, 0), a.blockCount(1, optimal));
    try t.expectEqual(@as(usize, 0), a.blockCount(1, target));
    try t.expectEqual(@as(u64, 0), a.freeBytes(1, optimal));
    try t.expectEqual(a.blockSizeFor(0) - 20, a.freeBytes(0, target));
    a.free(lin);
    a.free(opt);
    a.free(tgt);
    a.free(tgt2);
    a.free(other);
}

test "ranges of a fixed heap: first fit at an alignment, coalesced when freed, and no growing" {
    var r = try Ranges.init(t.allocator, 16);
    defer r.deinit();
    const a = try r.alloc(3, 1);
    const b = try r.alloc(2, 4);
    const c_ = try r.alloc(1, 1);
    try t.expectEqual(@as(u64, 0), a);
    try t.expectEqual(@as(u64, 4), b);
    try t.expectEqual(@as(u64, 3), c_); // the gap in front of b
    try t.expectEqual(@as(u64, 10), r.freeCount());
    try t.expectError(error.PoolFull, r.alloc(11, 1));
    r.free(a, 3);
    r.free(c_, 1); // joins a's range
    const d = try r.alloc(4, 1);
    try t.expectEqual(@as(u64, 0), d);
    r.free(b, 2);
    r.free(d, 4);
    try t.expectEqual(@as(u64, 16), r.freeCount());
    const whole = try r.alloc(16, 16);
    try t.expectEqual(@as(u64, 0), whole);
    try t.expectError(error.PoolFull, r.alloc(1, 1));
    r.free(whole, 16);
}

test "ranges fail cleanly when the host is out of memory" {
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, Ranges.init(failing.allocator(), 8));
    var r = try Ranges.init(t.allocator, 256);
    defer r.deinit();
    var tight = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0, .resize_fail_index = 0 });
    r.gpa = tight.allocator();
    // Each request leaves a gap in front of it, so the free list grows until it needs host memory it cannot have.
    var failed: ?Error = null;
    for (0..64) |_| {
        _ = r.alloc(1, 2) catch |e| {
            failed = e;
            break;
        };
    }
    try t.expectEqual(@as(?Error, error.OutOfHostMemory), failed);
    r.gpa = t.allocator;
}

test "mapped blocks hand out pointers at the allocation's offset" {
    var f: Fake = .{ .map = true };
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    const x = try a.alloc(reqOf(3));
    const y = try a.alloc(.{ .size = 1, .alignment = 4, .memory_type = 0, .category = linear });
    try t.expectEqual(@intFromPtr(x.mapped.?) + 4, @intFromPtr(y.mapped.?));
    a.free(x);
    a.free(y);
    f.map = false;
    const z = try a.alloc(.{ .size = 1, .alignment = 1, .memory_type = 1, .category = linear });
    try t.expect(z.mapped == null);
    a.free(z);
}

test "a zero-byte request still takes a byte" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    const x = try a.alloc(reqOf(0));
    const y = try a.alloc(reqOf(0));
    try t.expect(x.offset != y.offset);
    a.free(x);
    a.free(y);
}

test "deinit frees the blocks that are still held" {
    var f: Fake = .{};
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    _ = try a.alloc(reqOf(10));
    _ = try a.alloc(reqOf(dedicated_threshold));
    try t.expectEqual(@as(usize, 2), f.live());
    a.deinit();
    try t.expectEqual(@as(usize, 0), f.live());
}

test "a driver that is out of memory fails the request and leaves the pool usable" {
    var f: Fake = .{ .fail = true };
    var a = try Allocator.init(t.allocator, f.backend(), &big_heap);
    defer a.deinit();
    try t.expectError(error.OutOfDeviceMemory, a.alloc(reqOf(10)));
    try t.expectError(error.OutOfDeviceMemory, a.alloc(reqOf(dedicated_threshold)));
    f.fail = false;
    const x = try a.alloc(reqOf(10));
    a.free(x);
}

test "a host allocation failure at any point fails cleanly and leaks nothing" {
    var fail_at: usize = 0;
    while (fail_at < 40) : (fail_at += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = fail_at });
        var f: Fake = .{};
        const gpa = failing.allocator();
        var a = Allocator.init(gpa, f.backend(), &big_heap) catch {
            try t.expectEqual(@as(usize, 0), f.live());
            continue;
        };
        const x = a.alloc(reqOf(100));
        const y = a.alloc(.{ .size = dedicated_threshold, .alignment = 1, .memory_type = 1, .category = optimal });
        const z = a.alloc(reqOf(50));
        if (x) |v| a.free(v) else |e| try t.expectEqual(error.OutOfHostMemory, e);
        if (y) |v| a.free(v) else |e| try t.expectEqual(error.OutOfHostMemory, e);
        if (z) |v| a.free(v) else |e| try t.expectEqual(error.OutOfHostMemory, e);
        a.deinit();
        try t.expectEqual(@as(usize, 0), f.live());
    }
}
