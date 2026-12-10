// &todo: Rename into Sink

const std = @import("std");
const prot = @import("prot.zig");
const comm = @import("comm.zig");
const blob = @import("blob.zig");
const rubr = @import("rubr.zig");
const Env = rubr.Env;

pub const Error = error{
    ExpectedListeningServer,
};

pub const Server = struct {
    const Self = @This();

    env: Env,
    address: std.Io.net.IpAddress,
    store: *blob.Store,
    folder: []const u8,
    name: []const u8,

    allow_stop: bool = false,
    stop_requested: bool = false,
    server: ?std.Io.net.Server = null,

    pub fn init(self: *Self) !void {
        if (self.env.log.level(1)) |w|
            try w.print("Creating server on {f}\n", .{self.address});
        self.server = try self.address.listen(self.env.io, .{ .reuse_address = true });
    }

    pub fn deinit(self: *Self) void {
        if (self.server) |*server|
            server.deinit(self.env.io);
    }

    pub fn processOne(self: *Self) !void {
        var server = self.server orelse return error.ExpectedListeningServer;

        if (self.env.log.level(1)) |w|
            try rubr.flush.print(w, "\nWaiting for connection...\n", .{});

        var session = comm.Session{
            .env = self.env,
            .store = self.store,
            .base = self.folder,
            .name = self.name,
        };
        defer session.deinit();

        const local = local: {
            var stream = try server.accept(self.env.io);
            errdefer stream.close(self.env.io);
            if (self.env.log.level(1)) |w|
                try rubr.flush.print(w, "Received connection {f}\n", .{stream.socket.address});

            try session.init(stream);
            break :local switch (stream.socket.address) {
                .ip4 => |address| address.bytes[0] == 127,
                .ip6 => |address| std.mem.eql(u8, &address.bytes, &std.Io.net.Ip6Address.loopback(0).bytes),
            };
        };

        self.stop_requested = try session.runServer(self.allow_stop and local);
    }
};
