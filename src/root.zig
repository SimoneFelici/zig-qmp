const std = @import("std");

pub const Address = union(enum) {
    unix: []const u8,
    tcp: std.Io.net.IpAddress,
};

pub fn connect(io: std.Io, address: Address) !std.Io.net.Stream {
    switch (address) {
        .unix => |path| {
            const unix: std.Io.net.UnixAddress = try .init(path);
            return unix.connect(io);
        },
        .tcp => |tcp| return tcp.connect(io, .{ .mode = .stream }),
    }
}
