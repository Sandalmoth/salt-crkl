const std = @import("std");
const log = std.log.scoped(.slot_pool);

const Detail = packed struct(u32) {
    slot: u21,
    generation: u11,
};

/// K should be an enum(u32)
pub fn HandlePool(comptime K: type, comptime V: type) type {
    return struct {
        const Self = @This();

        top: u32,
        slots: []u32,
        generations: []u16,
        values: []V,

        pub fn init(gpa: std.mem.Allocator, capacity: u32) !Self {
            std.debug.assert(capacity <= 1024 * 1024);
            const slots = try gpa.alloc(u32, capacity);
            errdefer gpa.free(slots);
            const generations = try gpa.alloc(u16, capacity);
            errdefer gpa.free(generations);
            const values = try gpa.alloc(V, capacity);
            errdefer gpa.free(values);
            for (0..capacity) |i| {
                slots[i] = @intCast(i);
                generations[i] = 0;
            }
            return .{
                .top = capacity,
                .slots = slots,
                .generations = generations,
                .values = values,
            };
        }

        pub fn deinit(pool: *Self, gpa: std.mem.Allocator) void {
            if (pool.top != @as(u32, @intCast(pool.slots.len))) log.debug(
                "not empty on deinit expected {} actual {}",
                .{ pool.slots.len, pool.top },
            );
            gpa.free(pool.slots);
            gpa.free(pool.generations);
            gpa.free(pool.values);
            pool.* = undefined;
        }

        pub fn acquire(pool: *Self) !K {
            if (pool.top == 0) return error.OutOfMemory;
            pool.top -= 1;
            const slot = pool.slots[pool.top];
            const generation = pool.generations[slot];
            return @fromBackingInt(@backingInt(Detail{
                .generation = @intCast(generation),
                .slot = @intCast(slot),
            }));
        }

        pub fn release(pool: *Self, handle: K) void {
            const detail: Detail = @fromBackingInt(@backingInt(handle));
            std.debug.assert(pool.top < @as(u32, @intCast(pool.slots.len)));
            std.debug.assert(pool.generations[detail.slot] == detail.generation);
            pool.slots[pool.top] = detail.slot;
            pool.generations[detail.slot] += 1;
            pool.generations[detail.slot] %= 1024;
            pool.top += 1;
        }

        pub fn get(pool: *Self, handle: K) *V {
            const detail: Detail = @fromBackingInt(@backingInt(handle));
            std.debug.assert(pool.generations[detail.slot] == detail.generation);
            return &pool.values[detail.slot];
        }
    };
}
