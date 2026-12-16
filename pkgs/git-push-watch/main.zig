// Multiplexed WebSocket git-push watcher with libcurl and sd-bus.
// Holds one outbound WebSocket connection with Bearer auth and RFC 6455
// keepalive pings, pauses with zero wakeups while offline or suspended,
// and dispatches matching (repo, ref) events to Nix-approved local commands
// with per-rule SHA deduplication and local-HEAD skip.
const std = @import("std");
const c = @import("api.zig");
const event = @import("event.zig");

const nm_service = "org.freedesktop.NetworkManager";
const nm_path = "/org/freedesktop/NetworkManager";
const login_service = "org.freedesktop.login1";
const login_path = "/org/freedesktop/login1";
const login_iface = "org.freedesktop.login1.Manager";

const EnvPair = struct {
    key: [:0]const u8,
    val: [:0]const u8,
};

const Rule = struct {
    name: [:0]const u8,
    repo: []const u8,
    ref: ?[]const u8 = null,
    repo_dir: ?[:0]const u8 = null,
    working_directory: ?[:0]const u8 = null,
    command: [:null]?[*:0]u8,
    env: []EnvPair,
    last_sha: ?event.Sha = null,

    fn matches(self: *const Rule, ev: *const event.Event) bool {
        if (!std.mem.eql(u8, self.repo, ev.repo())) return false;
        if (self.ref) |want_ref| {
            if (!std.mem.eql(u8, want_ref, ev.ref())) return false;
        }
        return true;
    }
};

const Config = struct {
    url: [:0]const u8,
    token_file: ?[:0]const u8 = null,
    state_file: [:0]const u8,
    ping_sec: u32 = 45,
    pong_timeout_sec: u32 = 15,
    max_backoff_sec: u32 = 300,
    use_dbus: bool = true,
    once: bool = false,
    rules: []Rule,
};

const ConnState = enum {
    idle,
    connecting,
    connected,
};

fn logOut(msg: []const u8) void {
    _ = c.fwrite(msg.ptr, 1, msg.len, c.stdout);
    _ = c.fflush(c.stdout);
}

fn logErr(msg: []const u8) void {
    _ = c.fwrite(msg.ptr, 1, msg.len, c.stderr);
    _ = c.fflush(c.stderr);
}

fn nmStateIsOnline(state: u32) bool {
    return state == 0 or state >= 50;
}

fn readWholeFile(allocator: std.mem.Allocator, path: [*:0]const u8, max_bytes: usize) ?[]u8 {
    const fd = c.open(path, c.O_RDONLY | c.O_CLOEXEC, @as(c_uint, 0));
    if (fd < 0) return null;
    defer _ = c.close(fd);

    var buf = allocator.alloc(u8, max_bytes) catch return null;
    var total: usize = 0;
    while (total < max_bytes) {
        const n = c.read(fd, &buf[total], max_bytes - total);
        if (n < 0) {
            if (std.c._errno().* == c.EINTR) continue;
            allocator.free(buf);
            return null;
        }
        if (n == 0) break;
        total += @intCast(n);
    }
    return allocator.realloc(buf, total) catch buf[0..total];
}

fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const buf = try allocator.alloc(u8, s.len + 1);
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

fn loadConfig(allocator: std.mem.Allocator, path: [*:0]const u8) !Config {
    const raw = readWholeFile(allocator, path, 1024 * 1024) orelse return error.ReadConfigFailed;
    defer allocator.free(raw);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, raw, .{});
    defer parsed.deinit();

    if (parsed.value != .object) return error.InvalidConfig;
    const root = parsed.value.object;

    const url_v = root.get("url") orelse return error.MissingUrl;
    if (url_v != .string or url_v.string.len == 0) return error.InvalidUrl;

    var token_file_opt: ?[:0]const u8 = null;
    if (root.get("tokenFile")) |tv| {
        if (tv == .string and tv.string.len > 0) {
            token_file_opt = try dupeZ(allocator, tv.string);
        } else if (tv != .null) {
            return error.InvalidTokenFile;
        }
    }

    const state_v = root.get("stateFile") orelse return error.MissingStateFile;
    if (state_v != .string or state_v.string.len == 0) return error.InvalidStateFile;

    var ping_sec: u32 = 45;
    if (root.get("pingSec")) |v| {
        if (v != .integer or v.integer <= 0 or v.integer > 3600) return error.InvalidPingSec;
        ping_sec = @intCast(v.integer);
    }

    var pong_timeout_sec: u32 = 15;
    if (root.get("pongTimeoutSec")) |v| {
        if (v != .integer or v.integer <= 0 or v.integer > 300) return error.InvalidPongTimeoutSec;
        pong_timeout_sec = @intCast(v.integer);
    }

    var max_backoff_sec: u32 = 300;
    if (root.get("maxBackoffSec")) |v| {
        if (v != .integer or v.integer <= 0 or v.integer > 86400) return error.InvalidMaxBackoff;
        max_backoff_sec = @intCast(v.integer);
    }

    const rules_v = root.get("rules") orelse return error.MissingRules;
    if (rules_v != .array) return error.InvalidRules;

    const rules = try allocator.alloc(Rule, rules_v.array.items.len);
    for (rules_v.array.items, 0..) |item, idx| {
        if (item != .object) return error.InvalidRule;
        const obj = item.object;

        const name_v = obj.get("name") orelse return error.MissingRuleName;
        if (name_v != .string or name_v.string.len == 0) return error.InvalidRuleName;

        const repo_v = obj.get("repo") orelse return error.MissingRuleRepo;
        if (repo_v != .string or repo_v.string.len == 0) return error.InvalidRuleRepo;

        var ref_opt: ?[]const u8 = null;
        if (obj.get("ref")) |rv| {
            if (rv == .string) {
                ref_opt = try allocator.dupe(u8, rv.string);
            } else if (rv != .null) {
                return error.InvalidRuleRef;
            }
        }

        var repo_dir_opt: ?[:0]const u8 = null;
        if (obj.get("repoDir")) |dv| {
            if (dv == .string and dv.string.len > 0) {
                repo_dir_opt = try dupeZ(allocator, dv.string);
            } else if (dv != .null) {
                return error.InvalidRuleRepoDir;
            }
        }

        var work_dir_opt: ?[:0]const u8 = null;
        if (obj.get("workingDirectory")) |wv| {
            if (wv == .string and wv.string.len > 0) {
                work_dir_opt = try dupeZ(allocator, wv.string);
            } else if (wv != .null) {
                return error.InvalidRuleWorkingDirectory;
            }
        }

        const cmd_v = obj.get("command") orelse return error.MissingRuleCommand;
        if (cmd_v != .array or cmd_v.array.items.len == 0) return error.InvalidRuleCommand;
        const n_args = cmd_v.array.items.len;
        const cmd_raw = try allocator.alloc(?[*:0]u8, n_args + 1);
        for (cmd_v.array.items, 0..) |arg_v, aidx| {
            if (arg_v != .string) return error.InvalidRuleCommandArg;
            const z = try dupeZ(allocator, arg_v.string);
            cmd_raw[aidx] = z.ptr;
        }
        cmd_raw[n_args] = null;
        const cmd_argv: [:null]?[*:0]u8 = cmd_raw[0..n_args :null];

        var env_pairs: []EnvPair = &.{};
        if (obj.get("env")) |ev| {
            if (ev != .object) return error.InvalidRuleEnv;
            const pairs = try allocator.alloc(EnvPair, ev.object.count());
            var it = ev.object.iterator();
            var eidx: usize = 0;
            while (it.next()) |entry| {
                if (entry.value_ptr.* != .string) return error.InvalidRuleEnvValue;
                pairs[eidx] = .{
                    .key = try dupeZ(allocator, entry.key_ptr.*),
                    .val = try dupeZ(allocator, entry.value_ptr.*.string),
                };
                eidx += 1;
            }
            env_pairs = pairs;
        }

        rules[idx] = .{
            .name = try dupeZ(allocator, name_v.string),
            .repo = try allocator.dupe(u8, repo_v.string),
            .ref = ref_opt,
            .repo_dir = repo_dir_opt,
            .working_directory = work_dir_opt,
            .command = cmd_argv,
            .env = env_pairs,
            .last_sha = null,
        };
    }

    return .{
        .url = try dupeZ(allocator, url_v.string),
        .token_file = token_file_opt,
        .state_file = try dupeZ(allocator, state_v.string),
        .ping_sec = ping_sec,
        .pong_timeout_sec = pong_timeout_sec,
        .max_backoff_sec = max_backoff_sec,
        .rules = rules,
    };
}

fn appendJsonStr(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, s: []const u8) !void {
    try out.append(allocator, '"');
    for (s) |ch| {
        switch (ch) {
            '"' => try out.appendSlice(allocator, "\\\""),
            '\\' => try out.appendSlice(allocator, "\\\\"),
            '\n' => try out.appendSlice(allocator, "\\n"),
            '\r' => try out.appendSlice(allocator, "\\r"),
            '\t' => try out.appendSlice(allocator, "\\t"),
            else => try out.append(allocator, ch),
        }
    }
    try out.append(allocator, '"');
}

fn repoHeadSha(repo_dir: ?[:0]const u8) ?event.Sha {
    const dir = repo_dir orelse return null;
    var pipefd: [2]c_int = undefined;
    if (c.pipe(&pipefd) < 0) return null;

    const pid = c.fork();
    if (pid < 0) {
        _ = c.close(pipefd[0]);
        _ = c.close(pipefd[1]);
        return null;
    }
    if (pid == 0) {
        c.asw_unblock_signals();
        _ = c.close(pipefd[0]);
        _ = c.dup2(pipefd[1], c.STDOUT_FILENO);
        _ = c.close(pipefd[1]);
        const devnull = c.open("/dev/null", c.O_WRONLY, @as(c_uint, 0));
        if (devnull >= 0) {
            _ = c.dup2(devnull, c.STDERR_FILENO);
            _ = c.close(devnull);
        }
        var args = [_:null]?[*:0]u8{
            @constCast("git"),
            @constCast("-C"),
            @constCast(dir.ptr),
            @constCast("rev-parse"),
            @constCast("HEAD"),
        };
        _ = c.execvp("git", @ptrCast(&args));
        c._exit(127);
    }

    _ = c.close(pipefd[1]);
    var buf: [128]u8 = undefined;
    var total: usize = 0;
    while (total < buf.len) {
        const n = c.read(pipefd[0], &buf[total], buf.len - total);
        if (n < 0) {
            if (std.c._errno().* == c.EINTR) continue;
            break;
        }
        if (n == 0) break;
        total += @intCast(n);
    }
    _ = c.close(pipefd[0]);

    var status: c_int = 0;
    while (c.waitpid(pid, &status, 0) < 0) {
        if (std.c._errno().* != c.EINTR) return null;
    }
    if (!c.WIFEXITED(status) or c.WEXITSTATUS(status) != 0) return null;

    const trimmed = std.mem.trim(u8, buf[0..total], " \t\r\n");
    if (!event.isValidSha(trimmed)) return null;
    var out: event.Sha = undefined;
    @memcpy(&out, trimmed);
    return out;
}

fn runRuleCommand(rule: *const Rule, ev: *const event.Event) bool {
    var sha_z: [41]u8 = undefined;
    @memcpy(sha_z[0..40], &ev.sha);
    sha_z[40] = 0;

    var repo_z: [257]u8 = undefined;
    const repo_slice = ev.repo();
    @memcpy(repo_z[0..repo_slice.len], repo_slice);
    repo_z[repo_slice.len] = 0;

    var ref_z: [257]u8 = undefined;
    const ref_slice = ev.ref();
    @memcpy(ref_z[0..ref_slice.len], ref_slice);
    ref_z[ref_slice.len] = 0;

    const pid = c.fork();
    if (pid < 0) return false;
    if (pid == 0) {
        c.asw_unblock_signals();
        if (rule.working_directory) |wd| {
            if (c.chdir(wd.ptr) < 0) {
                c.perror("git-push-watch: chdir");
                c._exit(127);
            }
        }
        for (rule.env) |pair| {
            _ = c.setenv(pair.key.ptr, pair.val.ptr, 1);
        }
        _ = c.setenv("GIT_PUSH_SHA", &sha_z, 1);
        _ = c.setenv("GIT_PUSH_REPO", &repo_z, 1);
        _ = c.setenv("GIT_PUSH_REF", &ref_z, 1);
        _ = c.setenv("GIT_PUSH_RULE", rule.name.ptr, 1);
        _ = c.execvp(rule.command[0], @ptrCast(rule.command.ptr));
        c.perror("git-push-watch: exec command");
        c._exit(127);
    }

    var status: c_int = 0;
    while (c.waitpid(pid, &status, 0) < 0) {
        if (std.c._errno().* != c.EINTR) return false;
    }
    return c.WIFEXITED(status) and c.WEXITSTATUS(status) == 0;
}

const Watcher = struct {
    allocator: std.mem.Allocator,
    cfg: Config,
    sig_fd: c_int = -1,
    bus: ?*c.sd_bus = null,
    multi: ?*c.CURLM = null,
    easy: ?*c.CURL = null,
    headers: ?*c.curl_slist = null,
    errbuf: [c.CURL_ERROR_SIZE]u8 = undefined,

    conn_state: ConnState = .idle,
    ws_fd: c_int = -1,
    msg_buf: [65536]u8 = undefined,
    msg_len: usize = 0,
    msg_overflow: bool = false,
    msg_in_progress: bool = false,

    last_event_id_buf: [128]u8 = undefined,
    last_event_id_len: usize = 0,

    online: bool = true,
    sleeping: bool = false,
    connected_at_ms: i64 = 0,
    last_activity_ms: i64 = 0,
    awaiting_pong: bool = false,
    ping_sent_ms: i64 = 0,
    backoff_sec: u32 = 1,
    next_connect_ms: i64 = 0,
    last_err: [256]u8 = undefined,
    last_err_len: usize = 0,
    should_exit: bool = false,
    exit_code: c_int = 0,

    fn from(data: ?*anyopaque) *Watcher {
        return @ptrCast(@alignCast(data.?));
    }

    fn setLastEventId(self: *Watcher, eid: []const u8) void {
        if (!event.isSafeHeaderValue(eid)) return;
        @memcpy(self.last_event_id_buf[0..eid.len], eid);
        self.last_event_id_len = eid.len;
    }

    fn lastEventId(self: *const Watcher) []const u8 {
        return self.last_event_id_buf[0..self.last_event_id_len];
    }

    fn loadState(self: *Watcher) void {
        const raw = readWholeFile(self.allocator, self.cfg.state_file.ptr, 256 * 1024) orelse return;
        defer self.allocator.free(raw);

        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, raw, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const obj = parsed.value.object;

        if (obj.get("lastEventId")) |v| {
            if (v == .string) self.setLastEventId(v.string);
        } else if (obj.get("sha")) |v| {
            if (v == .string and event.isValidSha(v.string)) {
                self.setLastEventId(v.string);
            }
        }

        if (obj.get("rules")) |rv| {
            if (rv == .object) {
                for (self.cfg.rules) |*rule| {
                    if (rv.object.get(rule.name)) |sv| {
                        if (sv == .string and event.isValidSha(sv.string)) {
                            var sha: event.Sha = undefined;
                            @memcpy(&sha, sv.string);
                            rule.last_sha = sha;
                        }
                    }
                }
            }
        }
    }

    fn saveState(self: *Watcher) bool {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(self.allocator);

        out.appendSlice(self.allocator, "{\n  \"lastEventId\": ") catch return false;
        if (self.last_event_id_len > 0) {
            appendJsonStr(&out, self.allocator, self.lastEventId()) catch return false;
        } else {
            out.appendSlice(self.allocator, "null") catch return false;
        }
        out.appendSlice(self.allocator, ",\n  \"rules\": {") catch return false;

        var first = true;
        for (self.cfg.rules) |*rule| {
            const sha = rule.last_sha orelse continue;
            if (!first) {
                out.appendSlice(self.allocator, ",") catch return false;
            }
            first = false;
            out.appendSlice(self.allocator, "\n    ") catch return false;
            appendJsonStr(&out, self.allocator, rule.name) catch return false;
            out.appendSlice(self.allocator, ": ") catch return false;
            appendJsonStr(&out, self.allocator, &sha) catch return false;
        }
        if (!first) {
            out.appendSlice(self.allocator, "\n  ") catch return false;
        }
        out.appendSlice(self.allocator, "}\n}\n") catch return false;

        return c.asw_atomic_write_file(self.cfg.state_file.ptr, out.items.ptr, out.items.len) == 0;
    }

    fn logDedupErr(self: *Watcher, msg: []const u8) void {
        if (msg.len == self.last_err_len and std.mem.eql(u8, self.last_err[0..self.last_err_len], msg)) {
            return;
        }
        const n = @min(msg.len, self.last_err.len);
        @memcpy(self.last_err[0..n], msg[0..n]);
        self.last_err_len = n;
        logErr(msg);
    }

    fn clearDedupErr(self: *Watcher) void {
        self.last_err_len = 0;
    }

    fn resetMessage(self: *Watcher) void {
        self.msg_len = 0;
        self.msg_overflow = false;
        self.msg_in_progress = false;
    }

    fn stopConnection(self: *Watcher, send_close: bool) void {
        if (self.easy) |eh| {
            if (send_close and self.conn_state == .connected) {
                var sent: usize = 0;
                _ = c.asw_curl_ws_send(eh, "", 0, &sent, c.CURLWS_CLOSE);
            }
            _ = c.curl_multi_remove_handle(self.multi, eh);
            c.curl_easy_cleanup(eh);
            self.easy = null;
        }
        if (self.headers) |hdrs| {
            c.curl_slist_free_all(hdrs);
            self.headers = null;
        }
        self.conn_state = .idle;
        self.ws_fd = -1;
        self.awaiting_pong = false;
        self.resetMessage();
    }

    fn applyOnline(self: *Watcher, now_online: bool) void {
        if (now_online == self.online) return;
        self.online = now_online;
        if (!now_online) {
            self.stopConnection(true);
            self.next_connect_ms = 0;
            self.clearDedupErr();
            logOut("git-push-watch: network offline; pausing until connected\n");
        } else {
            self.backoff_sec = 1;
            self.next_connect_ms = 0;
            self.clearDedupErr();
            logOut("git-push-watch: network online; reconnecting\n");
        }
    }

    fn readNmState(self: *Watcher) void {
        const bus = self.bus orelse return;
        var state: u32 = 0;
        if (c.asw_sdbus_get_u32(bus, nm_service, nm_path, nm_service, "State", &state) >= 0) {
            self.applyOnline(nmStateIsOnline(state));
        }
    }

    fn onNmStateChanged(msg: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
        var state: u32 = 0;
        if (c.asw_sdbus_read_u32(msg, &state) > 0) {
            from(data).applyOnline(nmStateIsOnline(state));
        }
        return 0;
    }

    fn onNmOwnerChanged(msg: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
        if (c.asw_sdbus_read_name_owner_new(msg) != 0) {
            from(data).readNmState();
        }
        return 0;
    }

    fn onPrepareForSleep(msg: ?*c.sd_bus_message, data: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
        var active: c_int = 0;
        if (c.asw_sdbus_read_bool(msg, &active) > 0) {
            const self = from(data);
            if (active != 0) {
                self.sleeping = true;
                self.stopConnection(true);
                self.clearDedupErr();
                logOut("git-push-watch: system suspending; pausing stream\n");
            } else {
                self.sleeping = false;
                self.stopConnection(false);
                self.backoff_sec = 1;
                self.next_connect_ms = 0;
                self.clearDedupErr();
                logOut("git-push-watch: system resumed; reconnecting\n");
            }
        }
        return 0;
    }

    fn setupBus(self: *Watcher) void {
        if (!self.cfg.use_dbus) return;
        var bus: ?*c.sd_bus = null;
        if (c.sd_bus_open_system(&bus) < 0) {
            logErr("git-push-watch: system D-Bus unavailable; running without offline/sleep pause\n");
            return;
        }
        self.bus = bus;

        _ = c.sd_bus_match_signal(
            bus,
            null,
            nm_service,
            nm_path,
            nm_service,
            "StateChanged",
            onNmStateChanged,
            self,
        );
        _ = c.sd_bus_add_match(
            bus,
            null,
            "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" ++ nm_service ++ "'",
            onNmOwnerChanged,
            self,
        );
        _ = c.sd_bus_match_signal(
            bus,
            null,
            login_service,
            login_path,
            login_iface,
            "PrepareForSleep",
            onPrepareForSleep,
            self,
        );

        self.readNmState();
    }

    fn drainBus(self: *Watcher) void {
        const bus = self.bus orelse return;
        while (true) {
            const r = c.sd_bus_process(bus, null);
            if (r > 0) continue;
            if (r < 0) {
                logErr("git-push-watch: system D-Bus disconnected; falling back to timer reconnect\n");
                _ = c.sd_bus_unref(bus);
                self.bus = null;
                self.online = true;
                self.sleeping = false;
            }
            break;
        }
    }

    fn scheduleReconnect(self: *Watcher, reason: []const u8) void {
        var msg_buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(
            &msg_buf,
            "git-push-watch: {s}; retrying in {d}s\n",
            .{ reason, self.backoff_sec },
        ) catch "git-push-watch: connection error; retrying\n";
        self.logDedupErr(msg);
        self.next_connect_ms = c.asw_monotonic_ms() + @as(i64, self.backoff_sec) * 1000;
        const doubled = self.backoff_sec *| 2;
        self.backoff_sec = @min(doubled, self.cfg.max_backoff_sec);
    }

    fn startHandshake(self: *Watcher) bool {
        var hdrs: ?*c.curl_slist = null;
        hdrs = c.curl_slist_append(hdrs, "User-Agent: git-push-watch/2.0");

        if (self.cfg.token_file) |tf| {
            const raw = readWholeFile(self.allocator, tf.ptr, 8192) orelse {
                if (hdrs != null) c.curl_slist_free_all(hdrs);
                self.scheduleReconnect("token file unreadable");
                return false;
            };
            defer self.allocator.free(raw);
            const token = std.mem.trim(u8, raw, " \t\r\n");
            if (!event.isSafeToken(token)) {
                if (hdrs != null) c.curl_slist_free_all(hdrs);
                self.scheduleReconnect("token file empty or invalid");
                return false;
            }
            var auth_buf: [4200]u8 = undefined;
            const auth_z = std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}\x00", .{token}) catch {
                if (hdrs != null) c.curl_slist_free_all(hdrs);
                self.scheduleReconnect("token too long");
                return false;
            };
            hdrs = c.curl_slist_append(hdrs, @ptrCast(auth_z.ptr));
        }

        var last_id_hdr: [160]u8 = undefined;
        if (self.last_event_id_len > 0) {
            if (std.fmt.bufPrint(&last_id_hdr, "Last-Event-ID: {s}\x00", .{self.lastEventId()})) |hdr_z| {
                hdrs = c.curl_slist_append(hdrs, @ptrCast(hdr_z.ptr));
            } else |_| {}
        }

        const eh = c.curl_easy_init() orelse {
            if (hdrs != null) c.curl_slist_free_all(hdrs);
            self.scheduleReconnect("curl_easy_init failed");
            return false;
        };
        self.errbuf[0] = 0;

        const ok =
            c.asw_curl_set_str(eh, c.CURLOPT_URL, self.cfg.url.ptr) == c.CURLE_OK and
            c.asw_curl_set_ptr(eh, c.CURLOPT_HTTPHEADER, hdrs) == c.CURLE_OK and
            c.asw_curl_set_ptr(eh, c.CURLOPT_ERRORBUFFER, &self.errbuf) == c.CURLE_OK and
            c.asw_curl_set_long(eh, c.CURLOPT_CONNECT_ONLY, 2) == c.CURLE_OK and
            c.asw_curl_set_long(eh, c.CURLOPT_CONNECTTIMEOUT, 15) == c.CURLE_OK and
            c.asw_curl_set_long(eh, c.CURLOPT_TCP_KEEPALIVE, 1) == c.CURLE_OK and
            c.asw_curl_set_long(eh, c.CURLOPT_NOSIGNAL, 1) == c.CURLE_OK;

        if (!ok or c.curl_multi_add_handle(self.multi, eh) != c.CURLM_OK) {
            c.curl_easy_cleanup(eh);
            if (hdrs != null) c.curl_slist_free_all(hdrs);
            self.scheduleReconnect("failed to start websocket handshake");
            return false;
        }

        self.easy = eh;
        self.headers = hdrs;
        self.conn_state = .connecting;
        self.ws_fd = -1;
        return true;
    }

    const DispatchResult = enum {
        unmatched,
        handled,
        failed,
    };

    fn handleEvent(self: *Watcher, ev: *const event.Event) DispatchResult {
        var matched: usize = 0;
        var line_buf: [256]u8 = undefined;

        for (self.cfg.rules) |*rule| {
            if (!rule.matches(ev)) continue;
            matched += 1;

            if (rule.last_sha) |prev| {
                if (std.mem.eql(u8, &prev, &ev.sha)) {
                    if (std.fmt.bufPrint(&line_buf, "git-push-watch: [{s}] {s} -> already-synced\n", .{ rule.name, ev.sha[0..12] })) |l| logOut(l) else |_| {}
                    continue;
                }
            }

            if (repoHeadSha(rule.repo_dir)) |head| {
                if (std.mem.eql(u8, &head, &ev.sha)) {
                    rule.last_sha = ev.sha;
                    if (!self.saveState()) {
                        logErr("git-push-watch: failed to write state file\n");
                        return .failed;
                    }
                    if (std.fmt.bufPrint(&line_buf, "git-push-watch: [{s}] {s} -> originated-here\n", .{ rule.name, ev.sha[0..12] })) |l| logOut(l) else |_| {}
                    continue;
                }
            }

            if (!runRuleCommand(rule, ev)) {
                if (std.fmt.bufPrint(&line_buf, "git-push-watch: [{s}] {s} -> command failed\n", .{ rule.name, ev.sha[0..12] })) |l| logErr(l) else |_| {}
                return .failed;
            }

            rule.last_sha = ev.sha;
            if (!self.saveState()) {
                logErr("git-push-watch: failed to write state file\n");
                return .failed;
            }
            if (std.fmt.bufPrint(&line_buf, "git-push-watch: [{s}] {s} -> synced\n", .{ rule.name, ev.sha[0..12] })) |l| logOut(l) else |_| {}
        }

        const eid = ev.id();
        if (!std.mem.eql(u8, self.lastEventId(), eid)) {
            self.setLastEventId(eid);
            if (!self.saveState()) {
                logErr("git-push-watch: failed to write state file\n");
                return .failed;
            }
        }

        self.backoff_sec = 1;
        self.clearDedupErr();
        return if (matched > 0) .handled else .unmatched;
    }

    fn handleCompleteTextMessage(self: *Watcher) void {
        defer self.resetMessage();
        if (self.msg_overflow) return;
        const msg = self.msg_buf[0..self.msg_len];
        if (std.mem.eql(u8, msg, "pong")) {
            self.awaiting_pong = false;
            return;
        }
        const ev = event.parsePushMessage(msg) orelse return;
        switch (self.handleEvent(&ev)) {
            .failed => {
                self.stopConnection(true);
                if (self.cfg.once) {
                    self.should_exit = true;
                    self.exit_code = 1;
                    return;
                }
                self.scheduleReconnect("command failed");
            },
            .handled => {
                if (self.cfg.once) {
                    self.stopConnection(true);
                    self.should_exit = true;
                    self.exit_code = 0;
                }
            },
            .unmatched => {},
        }
    }

    fn drainWebSocket(self: *Watcher) void {
        const eh = self.easy orelse return;
        var chunk: [8192]u8 = undefined;

        while (self.conn_state == .connected and !self.should_exit) {
            var nread: usize = 0;
            var flags: c_int = 0;
            var bytesleft: i64 = 0;
            const rc = c.asw_curl_ws_recv(eh, &chunk, chunk.len, &nread, &flags, &bytesleft);
            if (rc == c.CURLE_AGAIN) {
                return;
            }
            if (rc != c.CURLE_OK) {
                const lived = c.asw_monotonic_ms() - self.connected_at_ms;
                self.stopConnection(false);
                if (self.cfg.once) {
                    logErr("git-push-watch: websocket receive error\n");
                    self.should_exit = true;
                    self.exit_code = 1;
                    return;
                }
                if (lived >= 30_000) self.backoff_sec = 1;
                const curl_err = std.mem.span(c.curl_easy_strerror(@intCast(rc)));
                self.scheduleReconnect(curl_err);
                return;
            }

            if (nread == 0 and flags == 0) {
                const lived = c.asw_monotonic_ms() - self.connected_at_ms;
                self.stopConnection(false);
                if (self.cfg.once) {
                    logErr("git-push-watch: websocket closed before matching event\n");
                    self.should_exit = true;
                    self.exit_code = 1;
                    return;
                }
                if (lived >= 30_000) self.backoff_sec = 1;
                self.scheduleReconnect("websocket closed");
                return;
            }

            self.last_activity_ms = c.asw_monotonic_ms();

            if ((flags & c.CURLWS_CLOSE) != 0) {
                const lived = c.asw_monotonic_ms() - self.connected_at_ms;
                self.stopConnection(true);
                if (self.cfg.once) {
                    logErr("git-push-watch: websocket closed by peer\n");
                    self.should_exit = true;
                    self.exit_code = 1;
                    return;
                }
                if (lived >= 30_000) self.backoff_sec = 1;
                self.scheduleReconnect("websocket closed by peer");
                return;
            }

            if ((flags & c.CURLWS_PONG) != 0) {
                self.awaiting_pong = false;
                continue;
            }

            if ((flags & c.CURLWS_PING) != 0) {
                continue;
            }

            if ((flags & c.CURLWS_TEXT) != 0 or self.msg_in_progress) {
                self.msg_in_progress = true;
                if (!self.msg_overflow) {
                    if (self.msg_len + nread > self.msg_buf.len) {
                        self.msg_overflow = true;
                    } else if (nread > 0) {
                        @memcpy(self.msg_buf[self.msg_len .. self.msg_len + nread], chunk[0..nread]);
                        self.msg_len += nread;
                    }
                }
                if (bytesleft == 0 and (flags & c.CURLWS_CONT) == 0) {
                    self.handleCompleteTextMessage();
                }
            }
        }
    }

    fn pollFds(self: *Watcher, include_ws: bool, timeout_ms: c_int) void {
        var pfds: [3]c.struct_pollfd = undefined;
        var nfds: c.nfds_t = 0;

        if (include_ws and self.ws_fd >= 0) {
            pfds[nfds] = .{ .fd = self.ws_fd, .events = c.POLLIN, .revents = 0 };
            nfds += 1;
        }
        if (self.sig_fd >= 0) {
            pfds[nfds] = .{ .fd = self.sig_fd, .events = c.POLLIN, .revents = 0 };
            nfds += 1;
        }
        if (self.bus) |bus| {
            const bfd = c.sd_bus_get_fd(bus);
            if (bfd >= 0) {
                const ev = c.sd_bus_get_events(bus);
                var pevents: c_short = c.POLLIN;
                if (ev > 0) pevents = @intCast(ev);
                pfds[nfds] = .{ .fd = bfd, .events = pevents, .revents = 0 };
                nfds += 1;
            }
        }
        if (nfds == 0) {
            const sleep_ms: c_int = if (timeout_ms < 0) 1000 else timeout_ms;
            _ = c.poll(null, 0, sleep_ms);
            return;
        }
        _ = c.poll(&pfds, nfds, timeout_ms);
    }

    fn pollConnecting(self: *Watcher) void {
        var extra: [2]c.struct_curl_waitfd = undefined;
        var n_extra: c_uint = 0;

        if (self.sig_fd >= 0) {
            extra[n_extra] = .{ .fd = self.sig_fd, .events = c.CURL_WAIT_POLLIN, .revents = 0 };
            n_extra += 1;
        }
        if (self.bus) |bus| {
            const bfd = c.sd_bus_get_fd(bus);
            if (bfd >= 0) {
                const ev = c.sd_bus_get_events(bus);
                var cevents: c_short = c.CURL_WAIT_POLLIN;
                if (ev > 0) {
                    cevents = 0;
                    if ((ev & c.POLLIN) != 0) cevents |= c.CURL_WAIT_POLLIN;
                    if ((ev & c.POLLOUT) != 0) cevents |= c.CURL_WAIT_POLLOUT;
                    if (cevents == 0) cevents = c.CURL_WAIT_POLLIN;
                }
                extra[n_extra] = .{ .fd = bfd, .events = cevents, .revents = 0 };
                n_extra += 1;
            }
        }

        var numfds: c_int = 0;
        _ = c.curl_multi_poll(self.multi, if (n_extra > 0) &extra else null, n_extra, 15_000, &numfds);
    }

    fn checkHandshake(self: *Watcher) void {
        var msgs_left: c_int = 0;
        while (c.curl_multi_info_read(self.multi, &msgs_left)) |info| {
            if (info.*.msg != c.CURLMSG_DONE) continue;
            const res = info.*.data.result;
            var http_code: c_long = 0;
            if (self.easy) |eh| {
                _ = c.asw_curl_get_response_code(eh, &http_code);
            }

            if (res != c.CURLE_OK) {
                var reason_buf: [192]u8 = undefined;
                const reason: []const u8 = blk: {
                    const err_str = std.mem.sliceTo(&self.errbuf, 0);
                    if (http_code >= 400) {
                        break :blk std.fmt.bufPrint(&reason_buf, "HTTP {d}", .{http_code}) catch "HTTP error";
                    }
                    if (err_str.len > 0) {
                        break :blk std.fmt.bufPrint(&reason_buf, "{s}", .{err_str}) catch "handshake failed";
                    }
                    const curl_err = std.mem.span(c.curl_easy_strerror(res));
                    break :blk std.fmt.bufPrint(&reason_buf, "{s}", .{curl_err}) catch "handshake failed";
                };
                self.stopConnection(false);
                if (self.cfg.once) {
                    logErr("git-push-watch: websocket handshake failed\n");
                    self.should_exit = true;
                    self.exit_code = 1;
                    return;
                }
                self.scheduleReconnect(reason);
                return;
            }

            var sock: c_int = -1;
            if (self.easy) |eh| {
                _ = c.asw_curl_get_activesocket(eh, &sock);
            }
            if (sock < 0) {
                self.stopConnection(false);
                if (self.cfg.once) {
                    self.should_exit = true;
                    self.exit_code = 1;
                    return;
                }
                self.scheduleReconnect("no active websocket fd after handshake");
                return;
            }

            const now = c.asw_monotonic_ms();
            self.ws_fd = sock;
            self.conn_state = .connected;
            self.connected_at_ms = now;
            self.last_activity_ms = now;
            self.awaiting_pong = false;
            self.resetMessage();
            self.clearDedupErr();
        }
    }

    fn stepConnected(self: *Watcher) void {
        self.drainWebSocket();
        if (self.conn_state != .connected or self.should_exit) return;

        const now = c.asw_monotonic_ms();
        const ping_ms: i64 = @as(i64, self.cfg.ping_sec) * 1000;
        const pong_timeout_ms: i64 = @as(i64, self.cfg.pong_timeout_sec) * 1000;

        if (self.awaiting_pong) {
            const elapsed = now - self.ping_sent_ms;
            if (elapsed >= pong_timeout_ms) {
                self.stopConnection(false);
                if (self.cfg.once) {
                    self.should_exit = true;
                    self.exit_code = 1;
                    return;
                }
                self.scheduleReconnect("ping timeout");
                return;
            }
            const wait_ms: c_int = @intCast(@min(pong_timeout_ms - elapsed, 300_000));
            self.pollFds(true, wait_ms);
            return;
        }

        const idle_ms = now - self.last_activity_ms;
        if (idle_ms >= ping_ms) {
            if (self.easy) |eh| {
                var sent: usize = 0;
                const rc = c.asw_curl_ws_send(eh, "hb", 2, &sent, c.CURLWS_PING);
                if (rc != c.CURLE_OK and rc != c.CURLE_AGAIN) {
                    self.stopConnection(false);
                    if (self.cfg.once) {
                        self.should_exit = true;
                        self.exit_code = 1;
                        return;
                    }
                    const curl_err = std.mem.span(c.curl_easy_strerror(@intCast(rc)));
                    self.scheduleReconnect(curl_err);
                    return;
                }
                self.awaiting_pong = true;
                self.ping_sent_ms = now;
                const wait_ms: c_int = @intCast(@min(pong_timeout_ms, 300_000));
                self.pollFds(true, wait_ms);
                return;
            }
        }

        const wait_ms: c_int = @intCast(@min(ping_ms - idle_ms, 300_000));
        self.pollFds(true, wait_ms);
    }

    fn run(self: *Watcher) c_int {
        if (c.curl_global_init(c.CURL_GLOBAL_DEFAULT) != c.CURLE_OK) {
            logErr("git-push-watch: curl_global_init failed\n");
            return 1;
        }
        defer c.curl_global_cleanup();

        self.multi = c.curl_multi_init();
        if (self.multi == null) {
            logErr("git-push-watch: curl_multi_init failed\n");
            return 1;
        }
        defer {
            self.stopConnection(true);
            _ = c.curl_multi_cleanup(self.multi);
        }

        self.sig_fd = c.asw_make_signalfd();
        defer if (self.sig_fd >= 0) {
            _ = c.close(self.sig_fd);
        };

        self.loadState();
        self.setupBus();
        defer if (self.bus) |bus| {
            _ = c.sd_bus_unref(bus);
        };

        while (!self.should_exit) {
            self.drainBus();
            if (self.sig_fd >= 0 and c.asw_drain_signalfd(self.sig_fd) != 0) {
                break;
            }

            if (!self.online or self.sleeping) {
                self.stopConnection(true);
                self.pollFds(false, -1);
                continue;
            }

            switch (self.conn_state) {
                .idle => {
                    const now = c.asw_monotonic_ms();
                    if (now < self.next_connect_ms) {
                        const rem = self.next_connect_ms - now;
                        const wait_ms: c_int = @intCast(@min(rem, 300_000));
                        self.pollFds(false, wait_ms);
                        continue;
                    }
                    if (!self.startHandshake()) {
                        if (self.cfg.once) return 1;
                        continue;
                    }
                },
                .connecting => {
                    var running: c_int = 0;
                    const mc = c.curl_multi_perform(self.multi, &running);
                    if (mc != c.CURLM_OK) {
                        self.stopConnection(false);
                        if (self.cfg.once) return 1;
                        self.scheduleReconnect("curl_multi_perform failed");
                        continue;
                    }
                    self.checkHandshake();
                    if (self.should_exit) break;
                    if (self.conn_state == .connecting) {
                        self.pollConnecting();
                    }
                },
                .connected => {
                    self.stepConnected();
                },
            }
        }
        return self.exit_code;
    }
};

fn usage() void {
    logErr("Usage: git-push-watch --config PATH [--token-file PATH] [--no-dbus] [--once]\n");
}

pub const panic = std.debug.FullPanic(fatal);
fn fatal(message: []const u8, _: ?usize) noreturn {
    _ = c.fwrite(message.ptr, 1, message.len, c.stderr);
    c.abort();
}

comptime {
    @export(&main, .{ .name = "main" });
}
pub fn main(argc: c_int, argv: [*][*c]const u8) callconv(.c) c_int {
    var config_path: ?[*:0]const u8 = null;
    var token_override: ?[*:0]const u8 = null;
    var use_dbus = true;
    var once = false;

    const total: usize = @intCast(argc);
    var i: usize = 1;
    while (i < total) : (i += 1) {
        const arg = std.mem.span(argv[i]);
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            usage();
            return 0;
        } else if (std.mem.eql(u8, arg, "--config") and i + 1 < total) {
            i += 1;
            config_path = argv[i];
        } else if (std.mem.eql(u8, arg, "--token-file") and i + 1 < total) {
            i += 1;
            token_override = argv[i];
        } else if (std.mem.eql(u8, arg, "--no-dbus")) {
            use_dbus = false;
        } else if (std.mem.eql(u8, arg, "--once")) {
            once = true;
        } else {
            usage();
            return 2;
        }
    }

    const path = config_path orelse {
        usage();
        return 2;
    };

    const allocator = std.heap.c_allocator;
    var cfg = loadConfig(allocator, path) catch |err| {
        var buf: [160]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "git-push-watch: config error: {s}\n", .{@errorName(err)})) |msg| logErr(msg) else |_| {}
        return 2;
    };
    if (token_override) |tf| {
        cfg.token_file = std.mem.span(tf);
    }
    cfg.use_dbus = use_dbus;
    cfg.once = once;

    var watcher: Watcher = .{
        .allocator = allocator,
        .cfg = cfg,
    };
    return watcher.run();
}
