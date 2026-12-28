const std = @import("std");
const qmp = @import("qmp");

pub fn main(init: std.process.Init) !void {
    const stream = try qmp.connect(init.io, .{ .unix = "/tmp/qmp.sock" });
    defer stream.close(init.io);

    var buffer: [4 * 1024]u8 = undefined;
    var reader = stream.reader(init.io, &buffer);

    var write_buffer: [1024]u8 = undefined;
    var writer = stream.writer(init.io, &write_buffer);

    var client: qmp.Client = try .init(init.gpa, &reader.interface, &writer.interface);

    _ = try client.execute("query-status", {});
    _ = try client.execute("query-qmp-schema", {});
    _ = try client.execute("hola", {});
    _ = try client.execute("quit", {});

    while (try client.next(init.gpa)) |message| {
        defer message.deinit();
        switch (message.value) {
            .event => |event| std.debug.print("event: {s}\n", .{event.name}),
            .success => |success| std.debug.print("response: {?d}\n", .{success.id}),
            .failure => |failure| std.debug.print("error: {s}\n", .{failure.desc}),
        }
    }
    std.debug.print("closed\n", .{});
}
