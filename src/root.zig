const std = @import("std");

const max_message_size = 10 * 1024 * 1024;

pub const ConnectError = std.Io.net.UnixAddress.InitError ||
    std.Io.net.UnixAddress.ConnectError ||
    std.Io.net.IpAddress.ConnectError;

pub const NextError = error{ ReadFailed, StreamTooLong, InvalidMessage, OutOfMemory };

pub const InitError = NextError || std.Io.Writer.Error || error{ Closed, CommandFailed };

pub const Client = struct {
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    next_id: u32 = 0,

    /// Capabilities Negotiation
    pub fn init(gpa: std.mem.Allocator, reader: *std.Io.Reader, writer: *std.Io.Writer) InitError!Client {
        var client: Client = .{ .reader = reader, .writer = writer };

        _ = try reader.takeDelimiter('\n') orelse return error.Closed;

        try writer.writeAll("{\"execute\": \"qmp_capabilities\"}");
        try writer.flush();

        const response = try client.next(gpa) orelse return error.Closed;
        defer response.deinit();
        if (response.value == .failure) return error.CommandFailed;

        return client;
    }

    /// Send a command and return the id
    pub fn execute(self: *Client, command: []const u8, arguments: anytype) std.Io.Writer.Error!u32 {
        const id = self.next_id;
        self.next_id += 1;

        try std.json.Stringify.value(.{ .execute = command, .arguments = arguments, .id = id }, .{}, self.writer);
        try self.writer.flush();

        return id;
    }

    /// Wait for the next message, null when QEMU closes the connection
    pub fn next(self: *Client, gpa: std.mem.Allocator) NextError!?std.json.Parsed(Message) {
        var json: std.Io.Writer.Allocating = .init(gpa);
        defer json.deinit();
        _ = self.reader.streamDelimiterLimit(&json.writer, '\n', .limited(max_message_size)) catch |err| switch (err) {
            error.WriteFailed => return error.OutOfMemory,
            else => |e| return e,
        };

        self.reader.discardAll(1) catch |err| switch (err) {
            error.EndOfStream => if (json.written().len == 0) return null,
            error.ReadFailed => return error.ReadFailed,
        };

        const parsed = std.json.parseFromSlice(Line, gpa, json.written(), .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidMessage,
        };
        errdefer parsed.deinit();

        const line = parsed.value;
        const message: Message = if (line.event) |name|
            .{ .event = .{ .name = name, .data = line.data } }
        else if (line.@"error") |err|
            .{ .failure = .{ .id = line.id, .class = err.class, .desc = err.desc } }
        else if (line.@"return") |value|
            .{ .success = .{ .id = line.id, .value = value } }
        else
            return error.InvalidMessage;

        return .{ .arena = parsed.arena, .value = message };
    }
};

pub const Message = union(enum) {
    event: Event,
    success: Success,
    failure: Failure,

    pub const Event = struct {
        name: []const u8,
        data: ?std.json.Value,
    };

    pub const Success = struct {
        id: ?u32,
        value: std.json.Value,
    };

    pub const Failure = struct {
        id: ?u32,
        class: []const u8,
        desc: []const u8,
    };
};

const Line = struct {
    id: ?u32 = null,
    @"return": ?std.json.Value = null,
    @"error": ?struct {
        class: []const u8,
        desc: []const u8,
    } = null,

    event: ?[]const u8 = null,
    data: ?std.json.Value = null,
};

pub const Address = union(enum) {
    unix: []const u8,
    tcp: std.Io.net.IpAddress,
};

pub fn connect(io: std.Io, address: Address) ConnectError!std.Io.net.Stream {
    switch (address) {
        .unix => |path| {
            const unix: std.Io.net.UnixAddress = try .init(path);
            return unix.connect(io);
        },
        .tcp => |tcp| return tcp.connect(io, .{ .mode = .stream }),
    }
}

test "connection" {
    const gpa = std.testing.allocator;

    var reader: std.Io.Reader = .fixed(
        \\{"QMP": {"version": {}, "capabilities": ["oob"]}}
        \\{"return": {}}
        \\{"event": "SHUTDOWN", "data": {"guest": false, "reason": "host-qmp-quit"}}
        \\{"return": {}, "id": 0}
        \\
    );
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);

    var client: Client = try .init(gpa, &reader, &writer);
    const id = try client.execute("quit", {});

    const event = (try client.next(gpa)).?;
    defer event.deinit();
    try std.testing.expectEqualStrings("SHUTDOWN", event.value.event.name);

    const response = (try client.next(gpa)).?;
    defer response.deinit();
    try std.testing.expectEqual(id, response.value.success.id.?);

    try std.testing.expect(try client.next(gpa) == null);
    try std.testing.expectEqualStrings(
        \\{"execute": "qmp_capabilities"}{"execute":"quit","id":0}
    , writer.buffered());
}

test "wrong command" {
    const gpa = std.testing.allocator;

    var reader: std.Io.Reader = .fixed(
        \\{"QMP": {"version": {}, "capabilities": ["oob"]}}
        \\{"return": {}}
        \\{"id": 0, "error": {"class": "CommandNotFound", "desc": "The command hola has not been found"}}
        \\
    );
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);

    var client: Client = try .init(gpa, &reader, &writer);
    const id = try client.execute("hola", {});

    const response = (try client.next(gpa)).?;
    defer response.deinit();
    try std.testing.expectEqual(id, response.value.failure.id.?);
    try std.testing.expectEqualStrings("CommandNotFound", response.value.failure.class);
}

test "arguments" {
    var reader: std.Io.Reader = .fixed("");
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);

    var client: Client = .{ .reader = &reader, .writer = &writer };
    _ = try client.execute("device_del", .{ .id = "usb0" });

    try std.testing.expectEqualStrings(
        \\{"execute":"device_del","arguments":{"id":"usb0"},"id":0}
    , writer.buffered());
}
