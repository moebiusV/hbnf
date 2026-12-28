// yield-driver.zig: parses the text on the command line with a `->` grammar (root `doc`, module p.zig) and prints what the
// root yields.
const std = @import("std");
const g = @import("p.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) std.process.exit(2);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    var err: [512]u8 = undefined;
    var line: usize = 0;
    var col: usize = 0;
    var out = std.Io.File.stdout().writerStreaming(init.io, &.{});
    if (g.parse_text(arena.allocator(), args[1], &err, &line, &col)) |v| {
        try out.interface.writeAll(v.str);
    } else |_| try out.interface.writeAll("error");
}
