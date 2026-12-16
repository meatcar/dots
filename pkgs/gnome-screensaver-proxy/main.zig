// Expose logind's graphical session to 1Password on non-GNOME desktops.
const std = @import("std");
const c = @import("api.zig");

const saver = "org.gnome.ScreenSaver";
const path = "/org/gnome/ScreenSaver";
const login = "org.freedesktop.login1";
const session = login ++ ".Session";

const Proxy = struct {
    system: ?*c.sd_bus = null,
    user: ?*c.sd_bus = null,
    loop: ?*c.sd_event = null,
    session_path: [*c]const u8 = null,
    active: c_int = 0,

    fn from(data: ?*anyopaque) *Proxy {
        return @ptrCast(@alignCast(data.?));
    }

    fn change(self: *Proxy, active: c_int) c_int {
        if (self.active == active) return 0;
        self.active = active;
        return c.sd_bus_emit_signal(self.user, path, saver, "ActiveChanged", "b", active);
    }

    fn signal(msg: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
        return from(data).change(c.sd_bus_message_is_signal(msg, session, "Lock"));
    }

    // Some lockers only update LockedHint. Ignore unrelated property changes
    // so an old hint cannot overwrite a fresh Lock signal.
    fn properties(msg: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
        var interface: [*c]const u8 = null;
        if (c.sd_bus_message_read(msg, "s", &interface) <= 0 or c.strcmp(interface, session) != 0) return 0;
        if (c.sd_bus_message_enter_container(msg, 'a', "{sv}") <= 0) return 0;
        while (c.sd_bus_message_enter_container(msg, 'e', "sv") > 0) {
            var key: [*c]const u8 = null;
            if (c.sd_bus_message_read(msg, "s", &key) <= 0) return 0;
            if (c.strcmp(key, "LockedHint") == 0) {
                var active: c_int = 0;
                if (c.sd_bus_message_read(msg, "v", "b", &active) > 0) return from(data).change(active);
                return 0;
            }
            if (c.sd_bus_message_skip(msg, "v") < 0 or c.sd_bus_message_exit_container(msg) < 0) return 0;
        }
        return 0;
    }

    // After a logind restart, resolve the session again and reseed GetActive.
    fn ownerChanged(msg: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
        var name: [*c]const u8 = null;
        var old: [*c]const u8 = null;
        if (c.sd_bus_message_read(msg, "ss", &name, &old) > 0 and old[0] != 0)
            return c.sd_event_exit(from(data).loop, 1);
        return 0;
    }

    fn run(self: *Proxy) !void {
        try check(c.sd_event_new(&self.loop));
        defer _ = c.sd_event_unref(self.loop);
        try check(c.sd_bus_open_system(&self.system));
        defer _ = c.sd_bus_close_unref(self.system);
        try check(c.sd_bus_open_user(&self.user));
        defer _ = c.sd_bus_close_unref(self.user);
        for ([_]?*c.sd_bus{ self.user, self.system }) |bus| {
            try check(c.sd_bus_attach_event(bus, self.loop, 0));
            try check(c.sd_bus_set_exit_on_disconnect(bus, 1));
        }

        try check(c.sd_bus_add_match(self.system, null, "type='signal',sender='org.freedesktop.DBus'," ++
            "interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" ++ login ++ "'", ownerChanged, self));

        // A user service is outside the session scope. "auto" resolves to
        // the user's display session and returns the canonical signal path.
        var reply: ?*c.sd_bus_message = null;
        try check(c.sd_bus_call_method(self.system, login, "/org/freedesktop/login1", login ++ ".Manager", "GetSession", null, &reply, "s", "auto"));
        defer _ = c.sd_bus_message_unref(reply);
        try check(c.sd_bus_message_read(reply, "o", &self.session_path));
        for ([_][*:0]const u8{ "Lock", "Unlock" }) |member|
            try check(c.sd_bus_match_signal(self.system, null, login, self.session_path, session, member, signal, self));
        try check(c.sd_bus_match_signal(self.system, null, login, self.session_path, "org.freedesktop.DBus.Properties", "PropertiesChanged", properties, self));
        try check(c.sd_bus_get_property_trivial(self.system, login, self.session_path, session, "LockedHint", null, 'b', &self.active));

        try check(c.register_screensaver(self.user, path, saver, self));
        try check(c.sd_bus_request_name(self.user, saver, 0));
        try check(c.sd_event_loop(self.loop));
        return error.Disconnected;
    }
};

export fn get_active(msg: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) c_int {
    return c.sd_bus_reply_method_return(msg, "b", Proxy.from(data).active);
}

export fn lock_session(msg: ?*c.sd_bus_message, data: ?*anyopaque, err: [*c]c.sd_bus_error) c_int {
    const self = Proxy.from(data);
    const result = c.sd_bus_call_method(self.system, login, self.session_path, session, "Lock", err, null, "");
    if (result < 0) return result;
    return c.sd_bus_reply_method_return(msg, "");
}

fn check(rc: c_int) !void {
    if (rc < 0) {
        _ = c.fprintf(c.stderr, "D-Bus: %s\n", c.strerror(-rc));
        return error.BusFailure;
    }
}

pub const panic = std.debug.FullPanic(fatal);
fn fatal(message: []const u8, _: ?usize) noreturn {
    _ = c.fwrite(message.ptr, 1, message.len, c.stderr);
    c.abort();
}

comptime {
    @export(&main, .{ .name = "main" });
}
pub fn main() callconv(.c) c_int {
    var proxy: Proxy = .{};
    proxy.run() catch |err| {
        _ = c.fprintf(c.stderr, "gnome-screensaver-proxy: %s\n", @errorName(err).ptr);
        return 1;
    };
    return 0;
}
