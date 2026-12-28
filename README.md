# zig-qmp

A small QMP client library.
You can send commands, read responses and events.

Requires Zig 0.17.1.

## Install

```sh
zig fetch --save git+https://github.com/SimoneFelici/zig-qmp
```

In `build.zig`:

```zig
const qmp = b.dependency("qmp", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("qmp", qmp.module("qmp"));
```

## Usage

```zig
const stream = try qmp.connect(io, .{ .unix = "/tmp/qmp.sock" });
defer stream.close(io);

var read_buffer: [4 * 1024]u8 = undefined;
var reader = stream.reader(io, &read_buffer);

var write_buffer: [1024]u8 = undefined;
var writer = stream.writer(io, &write_buffer);

var client: qmp.Client = try .init(gpa, &reader.interface, &writer.interface);

_ = try client.execute("query-status", {});
_ = try client.execute("device_del", .{ .id = "usb0" });

while (try client.next(gpa)) |message| {
    defer message.deinit();
    switch (message.value) {
        .event => |event| std.debug.print("event: {s}\n", .{event.name}),
        .success => |success| std.debug.print("response: {?d}\n", .{success.id}),
        .failure => |failure| std.debug.print("error: {s}\n", .{failure.desc}),
    }
}
```

- `execute` returns the id of the command, the response has the same id.
- `next` blocks until a message arrives. You can run it in a different thread than `execute`.

## Example

You can start QEMU with a QMP socket at `/tmp/qmp.sock`:
```sh
qemu-system-x86_64 -display none -qmp unix:/tmp/qmp.sock,server=on,wait=off
zig build run
```

## License

MIT
