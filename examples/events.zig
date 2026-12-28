const std = @import("std");
const qmp = @import("qmp");

pub fn main(init: std.process.Init) !void {
    const stream = try qmp.connect(init.io, .{ .unix = "/tmp/qmp.sock" });
    defer stream.close(init.io);
    std.debug.print("Connected", .{});
}
