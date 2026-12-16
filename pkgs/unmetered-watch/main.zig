// Watch the NetworkManager daemon, not individual connections. Run the policy
// helper only at startup and on transitions between known metering classes.
const std = @import("std");
const c = @import("api.zig");

const nm = "org.freedesktop.NetworkManager";
const path = "/org/freedesktop/NetworkManager";
const properties = "type='signal',sender='" ++ nm ++ "',path='" ++ path ++ "'," ++
    "interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',arg0='" ++ nm ++ "'";
const owner = "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus'," ++
    "member='NameOwnerChanged',arg0='" ++ nm ++ "'";

fn relevant(m: ?*c.sd_bus_message) bool {
    var key: [*c]const u8 = null;
    if (c.sd_bus_message_is_signal(m, "org.freedesktop.DBus", "NameOwnerChanged") > 0) {
        // A new owner may already have its final state. Ignore owner loss.
        return c.sd_bus_message_skip(m, "ss") > 0 and
            c.sd_bus_message_read_basic(m, 's', @ptrCast(&key)) > 0 and key[0] != 0;
    }

    // PropertiesChanged(sa{sv}as) can include Metered in either collection.
    if (c.sd_bus_message_skip(m, "s") <= 0 or c.sd_bus_message_enter_container(m, 'a', "{sv}") <= 0) return false;
    while (c.sd_bus_message_enter_container(m, 'e', "sv") > 0) {
        if (c.sd_bus_message_read_basic(m, 's', @ptrCast(&key)) <= 0) return false;
        if (c.strcmp(key, "Metered") == 0) return true;
        if (c.sd_bus_message_skip(m, "v") <= 0 or c.sd_bus_message_exit_container(m) < 0) return false;
    }
    if (c.sd_bus_message_exit_container(m) < 0 or c.sd_bus_message_enter_container(m, 'a', "s") <= 0) return false;
    while (c.sd_bus_message_read_basic(m, 's', @ptrCast(&key)) > 0) {
        if (c.strcmp(key, "Metered") == 0) return true;
    }
    return false;
}

fn changed(m: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const dirty: *bool = @ptrCast(data.?);
    if (relevant(m)) dirty.* = true;
    return 0;
}

const Class = enum { metered, unmetered };

fn readClass(bus: ?*c.sd_bus) ?Class {
    var value: u32 = 0;
    const r = c.sd_bus_get_property_trivial(bus, nm, path, nm, "Metered", null, 'u', &value);
    if (r < 0) {
        _ = c.fprintf(c.stderr, "Cannot read NetworkManager Metered: %s\n", c.strerror(-r));
        return null;
    }
    return switch (value) {
        1, 3 => .metered,
        2, 4 => .unmetered,
        else => null,
    };
}

fn apply(helper: [*c]const u8, class: Class) !void {
    const pid = c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        _ = c.execl(helper, helper, @tagName(class).ptr, @as(?*anyopaque, null));
        c.perror(helper);
        c._exit(127);
    }
    var status: c_int = 0;
    if (c.waitpid(pid, &status, 0) < 0 or status != 0) return error.ApplyFailed;
}

fn watch(helper: [*c]const u8) !void {
    var bus: ?*c.sd_bus = null;
    if (c.sd_bus_open_system(&bus) < 0) return error.OpenSystemBusFailed;
    defer _ = c.sd_bus_unref(bus);
    var dirty = true;
    for ([_][*:0]const u8{ properties, owner }) |match| {
        if (c.sd_bus_add_match(bus, null, match, changed, &dirty) < 0) return error.SubscribeFailed;
    }

    // Subscribe before reading. Drain queued signals after each helper run
    // and re-read the current value once, avoiding stale intermediate states.
    var previous: ?Class = null;
    while (true) {
        const r = c.sd_bus_process(bus, null);
        if (r < 0) return error.ProcessFailed;
        if (r > 0) continue;
        if (dirty) {
            dirty = false;
            const now = readClass(bus) orelse continue;
            if (now != previous) {
                try apply(helper, now);
                previous = now;
            }
            continue;
        }
        if (c.sd_bus_wait(bus, std.math.maxInt(u64)) < 0) return error.WaitFailed;
    }
}

pub const panic = std.debug.FullPanic(fatal);
fn fatal(message: []const u8, _: ?usize) noreturn {
    _ = c.write(c.STDERR_FILENO, message.ptr, message.len);
    c.abort();
}

comptime {
    @export(&main, .{ .name = "main" });
}
pub fn main(argc: c_int, argv: [*][*c]const u8) callconv(.c) c_int {
    if (argc != 2) {
        _ = c.fputs("Usage: unmetered-watch /path/to/transition-helper\n", c.stderr);
        return 1;
    }
    watch(argv[1]) catch |err| {
        _ = c.fprintf(c.stderr, "unmetered-watch: %s\n", @errorName(err).ptr);
        return 1;
    };
    return 0;
}
