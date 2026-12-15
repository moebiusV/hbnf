// tests/zignest.sh: each line of inputs.txt parsed under the leak-checking allocator, the tree released by deinit_top.  A box a failed
// alternative made and the parser did not free shows as a LEAK; one it freed twice, or freed though the tree still holds it, shows
// as an invalid or double free (a crash).
const std = @import("std");
const g = @import("g.zig");

pub fn main() void {
    var da: std.heap.DebugAllocator(.{}) = .init;
    const alloc = da.allocator();
    var lines = std.mem.splitScalar(u8, @embedFile("inputs.txt"), '\n');
    while (lines.next()) |t| {
        if (t.len == 0) continue;
        var err: [512]u8 = undefined;
        var el: usize = 0;
        var ec: usize = 0;
        var c = g.parse_text(alloc, t, &err, &el, &ec) catch {
            std.debug.print("REJECT\n", .{});
            continue;
        };
        std.debug.print("OK\n", .{});
        g.deinit_top(&c, alloc);
    }
    if (da.deinit() == .leak) std.debug.print("LEAK\n", .{});
}
