// An enum-typed bit field: the nibble is read as the enum of the text rule it names; a value the enum has no word for is refused.
const std = @import("std");
const g = @import("enumf.zig");

fn show(what: []const u8, text: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var err: [512]u8 = undefined;
    var l: usize = 0;
    var c: usize = 0;
    if (g.parse_text(arena.allocator(), text, &err, &l, &c)) |out| {
        std.debug.print("{s}: sub={d} reg={d}{s}\n", .{ what, @intFromEnum(out.instr.sub), out.instr.reg, if (out.instr.sub == .ldu) " (LDU)" else "" });
    } else |_| {
        std.debug.print("{s}: error\n{s}\n", .{ what, std.mem.sliceTo(&err, 0) });
    }
}

pub fn main() void {
    show("add", "I:\x03;");
    show("sub", "I:\x1f;");
    show("ldu", "I:\x45;");
    show("two", "I:\x23;");
    show("five", "I:\x50;");
}
