// Netdata external collector for the physical IPv4 uplink.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("api.zig");

const interval = 10;
const grace_ms = 30_000;
const nm = "org.freedesktop.NetworkManager";
const nm_path = "/org/freedesktop/NetworkManager";
const cloudflare = "1.1.1.1";
const google = "8.8.8.8";
const diagnose_path = "@diagnose@";

const Link = struct {
    metered: bool = false,
    offline: bool = false,

    fn fromProperties(metered: u32, networking: c_int, wifi: c_int) Link {
        // NM_METERED_YES and NM_METERED_GUESS_YES.
        return .{ .metered = metered == 1 or metered == 3, .offline = networking == 0 or wifi == 0 };
    }
};

const Network = struct {
    bus: ?*c.sd_bus = null,
    dirty: bool = true,
    link: Link = .{},

    fn reset(self: *Network) void {
        _ = c.sd_bus_close_unref(self.bus);
        self.* = .{};
    }

    fn invalidate(_: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
        const self: *Network = @ptrCast(@alignCast(data.?));
        self.dirty = true;
        return 0;
    }

    fn check(result: c_int) !void {
        if (result < 0) {
            _ = c.fprintf(c.stderr, "connectivity: NetworkManager: %s\n", c.strerror(-result));
            return error.NetworkManager;
        }
    }

    // Subscribe before reading, including when NetworkManager changes owner.
    // Drain the queued signals on our normal schedule without an event loop.
    fn read(self: *Network) !Link {
        errdefer self.reset();
        if (self.bus == null) {
            try check(c.sd_bus_open_system(&self.bus));
            try check(c.sd_bus_set_method_call_timeout(self.bus, 1_000_000));
            try check(c.sd_bus_match_signal(self.bus, null, nm, nm_path, "org.freedesktop.DBus.Properties", "PropertiesChanged", invalidate, self));
            try check(c.sd_bus_add_match(self.bus, null, "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus'," ++
                "member='NameOwnerChanged',arg0='" ++ nm ++ "'", invalidate, self));
        }
        while (true) {
            const result = c.sd_bus_process(self.bus, null);
            try check(result);
            if (result == 0) break;
        }
        return self.cached(properties);
    }

    fn cached(self: *Network, comptime fetch: anytype) !Link {
        if (self.dirty) {
            self.dirty = false;
            self.link = try fetch(self.bus);
        }
        return self.link;
    }

    fn properties(bus: ?*c.sd_bus) !Link {
        var metered: u32 = undefined;
        var networking: c_int = undefined;
        var wifi: c_int = undefined;
        try check(c.sd_bus_get_property_trivial(bus, nm, nm_path, nm, "Metered", null, 'u', &metered));
        try check(c.sd_bus_get_property_trivial(bus, nm, nm_path, nm, "NetworkingEnabled", null, 'b', &networking));
        try check(c.sd_bus_get_property_trivial(bus, nm, nm_path, nm, "WirelessEnabled", null, 'b', &wifi));
        return Link.fromProperties(metered, networking, wifi);
    }
};

const Route = struct {
    index: u32 = 0,
    dev: [c.IF_NAMESIZE]u8 = @splat(0),
    gateway: [c.INET_ADDRSTRLEN]u8 = @splat(0),
    source: [4]u8 = @splat(0),

    fn same(a: Route, b: Route) bool {
        return a.index == b.index and std.mem.eql(u8, &a.dev, &b.dev) and
            std.mem.eql(u8, &a.gateway, &b.gateway) and std.mem.eql(u8, &a.source, &b.source);
    }

    // The main table follows NetworkManager, independent of VPN policy routes.
    fn consider(self: *Route, row: *c.struct_rtnl_route, metric: *u32) void {
        if (c.rtnl_route_get_table(row) != c.RT_TABLE_MAIN) return;
        if (c.rtnl_route_get_dst(row)) |dst| {
            if (c.nl_addr_get_prefixlen(dst) != 0) return;
        }
        const priority = c.rtnl_route_get_priority(row);
        if (self.index != 0 and priority >= metric.*) return;
        const hop = c.rtnl_route_nexthop_n(row, 0) orelse return;
        const gateway = c.rtnl_route_nh_get_gateway(hop) orelse return;
        const index = c.rtnl_route_nh_get_ifindex(hop);
        if (index <= 0 or c.nl_addr_get_len(gateway) != 4) return;

        var next: Route = .{ .index = @intCast(index) };
        if (c.inet_ntop(c.AF_INET, c.nl_addr_get_binary_addr(gateway), &next.gateway, next.gateway.len) == null) return;
        if (c.rtnl_route_get_pref_src(row)) |src| {
            if (c.nl_addr_get_len(src) == 4) {
                const bytes: *const [4]u8 = @ptrCast(c.nl_addr_get_binary_addr(src).?);
                next.source = bytes.*;
            }
        }
        self.* = next;
        metric.* = priority;
    }

    fn current() !Route {
        const socket = c.nl_socket_alloc() orelse return error.RouteSocket;
        defer c.nl_socket_free(socket);
        if (c.nl_connect(socket, c.NETLINK_ROUTE) < 0) return error.RouteConnect;
        var routes: ?*c.struct_nl_cache = null;
        const result = c.rtnl_route_alloc_cache(socket, c.AF_INET, 0, &routes);
        if (result < 0) {
            _ = c.fprintf(c.stderr, "connectivity: route dump: %s\n", c.nl_geterror(result));
            return error.RouteDump;
        }
        defer c.nl_cache_free(routes);
        var best: Route = .{};
        var metric: u32 = 0;
        var row = c.nl_cache_get_first(routes);
        while (row) |item| : (row = c.nl_cache_get_next(item)) {
            best.consider(@ptrCast(item), &metric);
        }
        if (best.index != 0 and c.if_indextoname(best.index, &best.dev) == null)
            return error.RouteInterface;
        return best;
    }
};

const RouteCache = struct {
    fd: c_int = -1,
    route: Route = .{},

    fn close(self: *RouteCache) void {
        if (self.fd >= 0) _ = c.close(self.fd);
        self.fd = -1;
    }

    // Any queued route/link change or overflow invalidates the snapshot.
    // Replace the subscription before dumping the table to avoid a race.
    fn read(self: *RouteCache) !Route {
        if (self.fd >= 0) {
            var pfd: c.struct_pollfd = .{ .fd = self.fd, .events = c.POLLIN };
            if (c.poll(&pfd, 1, 0) == 0) return self.route;
            self.close();
        }
        const addr: c.struct_sockaddr_nl = .{
            .nl_family = c.AF_NETLINK,
            .nl_groups = c.RTMGRP_IPV4_ROUTE | c.RTMGRP_LINK,
        };
        self.fd = c.socket(c.AF_NETLINK, c.SOCK_RAW | c.SOCK_CLOEXEC, c.NETLINK_ROUTE);
        if (self.fd < 0 or c.bind(self.fd, @ptrCast(&addr), @sizeOf(@TypeOf(addr))) < 0) {
            c.perror("connectivity: route notifications");
            self.close(); // Read the table each interval while notifications are unavailable.
        }
        errdefer self.close();
        self.route = try Route.current();
        return self.route;
    }
};

const Replies = struct {
    gateway: bool = false,
    cloudflare: bool = false,
    google: bool = false,

    fn record(self: *Replies, route: Route, host: []const u8) void {
        // liboping coalesces duplicates, including a gateway equal to a public IP.
        if (std.mem.eql(u8, host, std.mem.sliceTo(&route.gateway, 0))) self.gateway = true;
        if (std.mem.eql(u8, host, cloudflare)) self.cloudflare = true;
        if (std.mem.eql(u8, host, google)) self.google = true;
    }
};

const Probe = struct {
    session: ?*c.pingobj_t = null,

    fn reset(self: *Probe) void {
        if (self.session) |p| c.ping_destroy(p);
        self.session = null;
    }

    fn open(route: Route) !*c.pingobj_t {
        const p = c.ping_construct() orelse return error.PingAllocation;
        errdefer c.ping_destroy(p);
        var family: c_int = c.AF_INET;
        var timeout: f64 = 1.5;
        if (c.ping_setopt(p, c.PING_OPT_AF, &family) != 0 or
            c.ping_setopt(p, c.PING_OPT_DEVICE, @constCast(&route.dev)) != 0 or
            c.ping_setopt(p, c.PING_OPT_TIMEOUT, &timeout) != 0 or
            c.ping_setopt(p, c.PING_OPT_DATA, @constCast("")) != 0 or
            c.ping_host_add(p, &route.gateway) != 0 or
            c.ping_host_add(p, cloudflare) != 0 or c.ping_host_add(p, google) != 0)
            return failed(p);
        return p;
    }

    fn failed(p: *c.pingobj_t) error{PingFailed} {
        _ = c.fprintf(c.stderr, "connectivity: ping: %s\n", c.ping_get_error(p));
        return error.PingFailed;
    }

    fn read(self: *Probe, route: Route, comptime transport: type) !Replies {
        if (self.session == null) self.session = try transport.open(route);
        const p = self.session.?;
        const received = transport.send(p);
        if (received < 0) return transport.failed(p);
        if (received == 3) return .{ .gateway = true, .cloudflare = true, .google = true };
        var replies: Replies = .{};
        if (received == 0) return replies;
        var it = transport.first(p);
        while (it) |host| : (it = transport.next(host)) {
            var name: [c.INET_ADDRSTRLEN + 1]u8 = undefined;
            if (try transport.reply(host, &name)) |ip| replies.record(route, ip);
        }
        return replies;
    }

    const send = c.ping_send;
    const first = c.ping_iterator_get;
    const next = c.ping_iterator_next;

    fn reply(host: *c.pingobj_iter_t, name: *[c.INET_ADDRSTRLEN + 1]u8) !?[]const u8 {
        var latency: f64 = undefined;
        var len: usize = @sizeOf(f64);
        if (c.ping_iterator_get_info(host, c.PING_INFO_LATENCY, &latency, &len) != 0)
            return error.PingLatency;
        if (latency < 0) return null;
        len = name.len;
        if (c.ping_iterator_get_info(host, c.PING_INFO_USERNAME, name, &len) != 0)
            return error.PingName;
        return std.mem.sliceTo(name, 0);
    }
};

const Outage = enum { ok, gateway, internet, missing_route };
const Event = enum { recovered, gateway, internet };

const Monitor = struct {
    route: Route = .{},
    last: i64 = 0,
    ready: i64 = 0,
    missed: bool = false,
    outage: Outage = .ok,

    // CLOCK_BOOTTIME includes suspend. A gap or a new network restarts grace.
    fn sample(self: *Monitor, route: Route, now: i64, offline: bool, replies: Replies) ?Event {
        if (self.ready == 0 or !self.route.same(route) or (route.index == 0 and offline) or
            now - self.last > (interval + 2) * 1000)
            self.* = .{ .route = route, .ready = now + grace_ms };
        self.last = now;
        if (route.index == 0) {
            self.outage = if (now >= self.ready) .missing_route else .ok;
            return null;
        }
        const previous = self.outage;
        const missed = !replies.cloudflare and !replies.google;
        if (!missed) {
            self.outage = .ok;
        } else if (self.missed and now >= self.ready) {
            self.outage = if (replies.gateway) .internet else .gateway;
        }
        self.missed = missed;
        if (self.outage == previous) return null;
        return switch (self.outage) {
            .ok => .recovered,
            .internet => .internet,
            .gateway => .gateway,
            .missing_route => unreachable,
        };
    }
};

const charts = std.fmt.comptimePrint(
    \\CHART connectivity.link '' 'NetworkManager metered connection' 'state' uplink connectivity.link line 89999 {d}
    \\DIMENSION metered '' absolute 1 1
    \\CHART connectivity.reachable '' 'IPv4 probe replies' 'state' uplink connectivity.reachable line 90000 {d}
    \\DIMENSION gateway '' absolute 1 1
    \\DIMENSION cloudflare '' absolute 1 1
    \\DIMENSION google '' absolute 1 1
    \\CHART connectivity.outage '' 'Confirmed connectivity loss' 'state' uplink connectivity.outage line 90001 {d}
    \\DIMENSION gateway '' absolute 1 1
    \\DIMENSION internet '' absolute 1 1
    \\DIMENSION missing_route '' absolute 1 1
    \\
, .{ interval, interval, interval });

const Sample = struct {
    replies: ?Replies = null,
    outage: ?Outage = null,
    event: ?Event = null,

    fn render(self: Sample, w: *std.Io.Writer, link: Link) !void {
        try w.writeAll("BEGIN connectivity.link\nSET metered = ");
        try w.writeByte(digit(link.metered));
        try w.writeAll("\nEND\nBEGIN connectivity.reachable\n");
        if (self.replies) |r| {
            try w.print("SET gateway = {c}\nSET cloudflare = {c}\nSET google = {c}\n", .{
                digit(r.gateway), digit(r.cloudflare), digit(r.google),
            });
        }
        try w.writeAll("END\nBEGIN connectivity.outage\n");
        if (self.outage) |o| {
            try w.print("SET gateway = {c}\nSET internet = {c}\nSET missing_route = {c}\n", .{
                digit(o == .gateway), digit(o == .internet), digit(o == .missing_route),
            });
        }
        try w.writeAll("END\n");
    }

    fn digit(value: bool) u8 {
        return if (value) '1' else '0';
    }
};

fn diagnose(route: Route, event: Event) void {
    const pid = c.fork();
    if (pid < 0) return c.perror("connectivity: fork diagnostics");
    if (pid == 0) {
        c.closefrom(3);
        _ = c.execl(diagnose_path, diagnose_path, &route.dev, &route.gateway, @tagName(event).ptr, @as(?*anyopaque, null));
        c.perror("connectivity: exec diagnostics");
        c._exit(1);
    }
    var status: c_int = undefined;
    while (c.waitpid(pid, &status, 0) < 0) {
        if (c.__errno_location().* != c.EINTR) return c.perror("connectivity: wait for diagnostics");
    }
    if (status != 0) _ = c.fprintf(c.stderr, "connectivity: diagnostics failed (status %d)\n", status);
}

const Collector = struct {
    network: Network = .{},
    routes: RouteCache = .{},
    probe: Probe = .{},
    monitor: Monitor = .{},

    fn collect(self: *Collector, offline: bool) !Sample {
        errdefer {
            self.probe.reset();
            self.monitor = .{};
        }
        const route = try self.routes.read();
        if (!route.same(self.monitor.route)) self.probe.reset();
        var boot: c.struct_timespec = undefined;
        if (c.clock_gettime(c.CLOCK_BOOTTIME, &boot) != 0) return error.BootTime;
        const now = boot.tv_sec * 1000 + @divTrunc(boot.tv_nsec, 1_000_000);
        const replies = if (route.index == 0) null else try self.probe.read(route, Probe);
        const event = self.monitor.sample(route, now, offline, replies orelse .{});
        return .{ .replies = replies, .outage = self.monitor.outage, .event = event };
    }

    fn run(self: *Collector) !void {
        defer self.network.reset();
        defer self.routes.close();
        defer self.probe.reset();
        var buffer: [1024]u8 = undefined;
        var out = std.Io.Writer.fixed(&buffer);
        try out.writeAll(charts);
        while (true) {
            var deadline: c.struct_timespec = undefined;
            if (c.clock_gettime(c.CLOCK_MONOTONIC, &deadline) != 0) return error.Clock;
            deadline.tv_sec += interval;
            const link = self.network.read() catch Link{};
            const result = self.collect(link.offline) catch |err| missing: {
                _ = c.fprintf(c.stderr, "connectivity: sampling failed: %s\n", @errorName(err).ptr);
                break :missing Sample{};
            };
            // Publish a whole sample before potentially slow DNS and UPnP work.
            try result.render(&out, link);
            const bytes = out.buffered();
            if (c.write(c.STDOUT_FILENO, bytes.ptr, bytes.len) != bytes.len) return error.Output;
            out.end = 0;
            if (result.event) |event| diagnose(self.monitor.route, event);
            while (true) {
                const rc = c.clock_nanosleep(c.CLOCK_MONOTONIC, c.TIMER_ABSTIME, &deadline, null);
                if (rc == 0) break;
                if (rc != c.EINTR) return error.Sleep;
            }
        }
    }
};

// Use libc startup and a small panic handler while retaining Zig safety checks.
pub const panic = std.debug.FullPanic(fatal);

fn fatal(message: []const u8, _: ?usize) noreturn {
    _ = c.write(c.STDERR_FILENO, message.ptr, message.len);
    c.abort();
}

comptime {
    if (!builtin.is_test) @export(&main, .{ .name = "main" });
}

pub fn main() callconv(.c) c_int {
    var collector: Collector = .{};
    collector.run() catch |err| {
        _ = c.fprintf(c.stderr, "connectivity: %s\n", @errorName(err).ptr);
        return 1;
    };
    return 0;
}

const expect = std.testing.expect;
const test_route = Route{
    .index = 1,
    .dev = "wlan0".* ++ @as([c.IF_NAMESIZE - 5]u8, @splat(0)),
    .gateway = "192.0.2.1".* ++ @as([c.INET_ADDRSTRLEN - 9]u8, @splat(0)),
};

test "NetworkManager state is cached until invalidated" {
    const Fixture = struct {
        var reads: usize = 0;
        fn fetch(_: ?*c.sd_bus) !Link {
            reads += 1;
            return Link.fromProperties(if (reads == 1) 2 else 3, 1, @intFromBool(reads == 1));
        }
    };
    var n: Network = .{};
    try expect(!(try n.cached(Fixture.fetch)).metered);
    try expect(!(try n.cached(Fixture.fetch)).offline);
    try expect(Fixture.reads == 1);
    _ = Network.invalidate(null, &n, null);
    const changed = try n.cached(Fixture.fetch);
    try expect(changed.metered and changed.offline and Fixture.reads == 2);
    try expect(Link.fromProperties(0, 0, 1).offline);
    for (0..5) |value| {
        try expect(Link.fromProperties(@intCast(value), 1, 1).metered == (value == 1 or value == 3));
    }
}

test "default route ignores VPN and non-default prefixes, then prefers lower metrics" {
    const row = c.rtnl_route_alloc() orelse return error.OutOfMemory;
    defer c.rtnl_route_put(row);
    const hop = c.rtnl_route_nh_alloc() orelse return error.OutOfMemory;
    c.rtnl_route_add_nexthop(row, hop);
    var gateway: ?*c.struct_nl_addr = null;
    var src: ?*c.struct_nl_addr = null;
    var dst: ?*c.struct_nl_addr = null;
    try expect(c.nl_addr_parse("192.0.2.1", c.AF_INET, &gateway) == 0);
    defer c.nl_addr_put(gateway);
    try expect(c.nl_addr_parse("192.0.2.2", c.AF_INET, &src) == 0);
    defer c.nl_addr_put(src);
    try expect(c.nl_addr_parse("192.0.2.0/24", c.AF_INET, &dst) == 0);
    defer c.nl_addr_put(dst);
    c.rtnl_route_nh_set_gateway(hop, gateway);
    c.rtnl_route_nh_set_ifindex(hop, 1);
    try expect(c.rtnl_route_set_pref_src(row, src) == 0);
    var best: Route = .{};
    var metric: u32 = 0;
    c.rtnl_route_set_table(row, 51820);
    best.consider(row, &metric);
    try expect(best.index == 0);
    c.rtnl_route_set_table(row, c.RT_TABLE_MAIN);
    try expect(c.rtnl_route_set_dst(row, dst) == 0);
    best.consider(row, &metric);
    try expect(best.index == 0);
    c.nl_addr_set_prefixlen(dst, 0);
    c.rtnl_route_set_priority(row, 600);
    best.consider(row, &metric);
    try expect(best.index == 1 and std.mem.eql(u8, &best.gateway, &test_route.gateway));
    try expect(std.mem.eql(u8, &best.source, &.{ 192, 0, 2, 2 }));
    c.rtnl_route_nh_set_ifindex(hop, 2);
    c.rtnl_route_set_priority(row, 700);
    best.consider(row, &metric);
    try expect(best.index == 1);
    c.rtnl_route_set_priority(row, 100);
    best.consider(row, &metric);
    try expect(best.index == 2);
}

test "reuse a ping session and distinguish partial loss from execution errors" {
    const Fixture = struct {
        var opens: usize = 0;
        var result: c_int = 2;
        fn open(_: Route) !*c.pingobj_t {
            opens += 1;
            return c.ping_construct() orelse error.OutOfMemory;
        }
        fn send(_: *c.pingobj_t) c_int {
            return result;
        }
        fn failed(_: *c.pingobj_t) error{PingFailed} {
            return error.PingFailed;
        }
        fn first(_: *c.pingobj_t) ?usize {
            return 0;
        }
        fn next(i: usize) ?usize {
            return if (i < 2) i + 1 else null;
        }
        fn reply(i: usize, _: *[c.INET_ADDRSTRLEN + 1]u8) !?[]const u8 {
            return switch (i) {
                0 => google,
                1 => null,
                else => "192.0.2.1",
            };
        }
    };
    var probe: Probe = .{};
    defer probe.reset();
    const partial = try probe.read(test_route, Fixture);
    try expect(partial.gateway and !partial.cloudflare and partial.google);
    Fixture.result = 3;
    const up = try probe.read(test_route, Fixture);
    try expect(up.gateway and up.cloudflare and up.google and Fixture.opens == 1);
    Fixture.result = 0;
    const down = try probe.read(test_route, Fixture);
    try expect(!down.gateway and !down.cloudflare and !down.google);
    Fixture.result = -1;
    try std.testing.expectError(error.PingFailed, probe.read(test_route, Fixture));
}

test "two consecutive misses, outage transitions and recovery through either public target" {
    var m: Monitor = .{};
    const local: Replies = .{ .gateway = true };
    for (0..3) |i| try expect(m.sample(test_route, @intCast(i * 10000), false, .{ .google = true }) == null);
    try expect(m.sample(test_route, 30000, false, local) == null);
    try expect(m.sample(test_route, 40000, false, .{ .cloudflare = true }) == null);
    try expect(m.sample(test_route, 50000, false, local) == null);
    try expect(m.sample(test_route, 60000, false, local) == .internet);
    try expect(m.sample(test_route, 70000, false, local) == null and m.outage == .internet);
    try expect(m.sample(test_route, 80000, false, .{}) == .gateway);
    try expect(m.sample(test_route, 90000, false, .{ .google = true }) == .recovered);
    try expect(m.outage == .ok);
}

test "interface, source, gateway and suspend changes restart grace" {
    var m: Monitor = .{};
    var route = test_route;
    for ([_]i64{ 0, 30000, 60000, 90000, 3600000 }) |start| {
        switch (start) {
            30000 => route.index += 1,
            60000 => route.source[3] += 1,
            90000 => route.gateway[8] = '2',
            else => {},
        }
        for ([_]i64{ 0, 10000, 20000 }) |offset|
            try expect(m.sample(route, start + offset, false, .{}) == null and m.outage == .ok);
    }
    try expect(m.sample(route, 3630000, false, .{}) == .gateway);
    try expect(m.sample(.{}, 3640000, false, .{}) == null and m.outage == .ok);
}

test "missing route alerts only after grace and stays quiet when intentionally offline" {
    var m: Monitor = .{};
    try expect(m.sample(test_route, 0, false, .{ .google = true }) == null);
    for ([_]i64{ 10000, 20000, 30000 }) |now|
        try expect(m.sample(.{}, now, false, .{}) == null and m.outage == .ok);
    try expect(m.sample(.{}, 40000, false, .{}) == null and m.outage == .missing_route);
    try expect(m.sample(test_route, 50000, false, .{ .google = true }) == null and m.outage == .ok);
    for (6..13) |i| try expect(m.sample(.{}, @intCast(i * 10000), true, .{}) == null and m.outage == .ok);
    for ([_]i64{ 130000, 140000, 3600000 }) |now|
        try expect(m.sample(.{}, now, false, .{}) == null and m.outage == .ok);
}

test "Netdata output distinguishes packet loss from missing samples" {
    var buffer: [1024]u8 = undefined;
    var out = std.Io.Writer.fixed(&buffer);
    try out.writeAll(charts);
    const loss: Sample = .{ .replies = .{ .gateway = true }, .outage = .internet };
    try loss.render(&out, .{ .metered = true });
    try std.testing.expectEqualStrings(
        "BEGIN connectivity.link\nSET metered = 1\nEND\n" ++
            "BEGIN connectivity.reachable\nSET gateway = 1\nSET cloudflare = 0\nSET google = 0\nEND\n" ++
            "BEGIN connectivity.outage\nSET gateway = 0\nSET internet = 1\nSET missing_route = 0\nEND\n",
        out.buffered()[charts.len..],
    );
    out.end = 0;
    try (Sample{}).render(&out, .{});
    try std.testing.expectEqualStrings("BEGIN connectivity.link\nSET metered = 0\nEND\nBEGIN connectivity.reachable\nEND\nBEGIN connectivity.outage\nEND\n", out.buffered());
}
