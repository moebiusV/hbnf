// tests/zignest.sh: one input (in.dat, embedded), parsed; the verdict is printed, the time is the suite's to take.
const std = @import("std");
const g = @import("g.zig");

pub fn main() void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var err: [512]u8 = undefined;
    var l: usize = 0;
    var c: usize = 0;
    if (g.parse_text(arena.allocator(), @embedFile("in.dat"), &err, &l, &c)) |_| {
        std.debug.print("OK\n", .{});
    } else |_| {
        std.debug.print("REJECT\n", .{});
    }
}
