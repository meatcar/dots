// Mirror the default microphone on the ThinkPad mute LED, via PipeWire's
// Pulse server. No recording stream, polling timer, or per-event processes.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("api.zig");

fn writeLed(on: bool) !void {
    // systemd passes the single OpenFile descriptor at fd 3. Sysfs expects
    // each new value at offset zero even when the descriptor stays open.
    const value: []const u8 = if (on) "1\n" else "0\n";
    const n = c.pwrite(3, value.ptr, value.len, 0);
    if (n < 0) c.perror("writing microphone LED on fd 3");
    if (n != value.len) return error.LedWriteFailed;
}

const Monitor = struct {
    phase: enum { connecting, subscribing, ready, failed } = .connecting,
    dirty: bool = true,
    pending: bool = false,
    muted: bool = false,
    led: bool = false,

    fn from(data: ?*anyopaque) *Monitor {
        return @ptrCast(@alignCast(data.?));
    }

    fn subscribed(_: ?*c.pa_context, success: c_int, data: ?*anyopaque) callconv(.c) void {
        from(data).phase = if (success != 0) .ready else .failed;
    }

    fn changed(_: ?*c.pa_context, _: c.pa_subscription_event_type_t, _: u32, data: ?*anyopaque) callconv(.c) void {
        from(data).dirty = true;
    }

    fn source(ctx: ?*c.pa_context, info: [*c]const c.pa_source_info, eol: c_int, data: ?*anyopaque) callconv(.c) void {
        const self = from(data);
        if (eol == 0) {
            // A sink's monitor may be the fallback when there is no mic.
            self.muted = info.*.monitor_of_sink == c.PA_INVALID_INDEX and info.*.mute != 0;
            return;
        }
        self.pending = false;
        if (eol < 0 and c.pa_context_errno(ctx) != c.PA_ERR_NOENTITY) self.phase = .failed;
    }

    fn step(self: *Monitor, ctx: ?*c.pa_context) !void {
        switch (self.phase) {
            .connecting => {
                // Subscribe first so a change during startup cannot be lost.
                c.pa_context_set_subscribe_callback(ctx, changed, self);
                const mask = c.PA_SUBSCRIPTION_MASK_SERVER | c.PA_SUBSCRIPTION_MASK_SOURCE;
                c.pa_operation_unref(c.pa_context_subscribe(ctx, mask, subscribed, self) orelse return error.SubscribeFailed);
                self.phase = .subscribing;
            },
            .subscribing => {},
            .failed => return error.PulseRequestFailed,
            .ready => {
                // Collapse bursts into one outstanding query and discard a
                // superseded result if another change arrived in the meantime.
                if (self.pending) return;
                if (self.dirty) {
                    self.dirty = false;
                    self.pending = true;
                    self.muted = false;
                    c.pa_operation_unref(c.pa_context_get_source_info_by_name(ctx, "@DEFAULT_SOURCE@", source, self) orelse return error.SourceQueryFailed);
                } else if (self.led != self.muted) {
                    try writeLed(self.muted);
                    self.led = self.muted;
                }
            },
        }
    }
};

fn run() !void {
    // Clear any kernel trigger before following the session's software mute.
    try writeLed(false);
    const loop = c.pa_mainloop_new() orelse return error.MainloopFailed;
    defer c.pa_mainloop_free(loop);
    const ctx = c.pa_context_new(c.pa_mainloop_get_api(loop), "t14-micmuteled") orelse return error.ContextFailed;
    defer c.pa_context_unref(ctx);
    errdefer _ = c.fprintf(c.stderr, "Pulse server: %s\n", c.pa_strerror(c.pa_context_errno(ctx)));
    if (c.pa_context_connect(ctx, null, c.PA_CONTEXT_NOAUTOSPAWN, null) < 0) return error.ConnectFailed;
    defer c.pa_context_disconnect(ctx);

    var monitor: Monitor = .{};
    while (true) {
        switch (c.pa_context_get_state(ctx)) {
            c.PA_CONTEXT_READY => try monitor.step(ctx),
            c.PA_CONTEXT_FAILED, c.PA_CONTEXT_TERMINATED => return error.Disconnected,
            else => {},
        }
        if (c.pa_mainloop_iterate(loop, 1, null) < 0) return error.MainloopFailed;
    }
}

pub const panic = std.debug.FullPanic(fatal);
fn fatal(message: []const u8, _: ?usize) noreturn {
    _ = c.write(c.STDERR_FILENO, message.ptr, message.len);
    c.abort();
}

comptime {
    if (!builtin.is_test) @export(&main, .{ .name = "main" });
}

pub fn main() callconv(.c) c_int {
    run() catch |err| {
        _ = c.fprintf(c.stderr, "t14-micmuteled: %s\n", @errorName(err).ptr);
        return 1;
    };
    return 0;
}

test "only a muted microphone lights the LED, never a sink monitor" {
    var monitor: Monitor = .{};
    var info: c.pa_source_info = undefined;
    info.monitor_of_sink = c.PA_INVALID_INDEX;
    info.mute = 1;
    Monitor.source(null, &info, 0, &monitor);
    try std.testing.expect(monitor.muted);
    info.mute = 0;
    Monitor.source(null, &info, 0, &monitor);
    try std.testing.expect(!monitor.muted);
    info.monitor_of_sink = 42;
    info.mute = 1;
    Monitor.source(null, &info, 0, &monitor);
    try std.testing.expect(!monitor.muted);
}

test "source changes while a query is pending request one fresh result" {
    var monitor: Monitor = .{ .phase = .ready, .dirty = false, .pending = true };
    Monitor.changed(null, 0, 1, &monitor);
    Monitor.changed(null, 0, 2, &monitor);
    try monitor.step(null);
    try std.testing.expect(monitor.pending and monitor.dirty);
    Monitor.source(null, null, 1, &monitor);
    try std.testing.expect(!monitor.pending and monitor.dirty);
}
