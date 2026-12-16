const std = @import("std");

pub const Sha = [40]u8;

pub const Event = struct {
    sha: Sha,
    id_buf: [128]u8 = undefined,
    id_len: usize = 0,
    repo_buf: [256]u8 = undefined,
    repo_len: usize = 0,
    ref_buf: [256]u8 = undefined,
    ref_len: usize = 0,

    pub fn id(self: *const Event) []const u8 {
        if (self.id_len > 0) return self.id_buf[0..self.id_len];
        return &self.sha;
    }

    pub fn repo(self: *const Event) []const u8 {
        return self.repo_buf[0..self.repo_len];
    }

    pub fn ref(self: *const Event) []const u8 {
        return self.ref_buf[0..self.ref_len];
    }
};

pub fn isValidSha(slice: []const u8) bool {
    if (slice.len != 40) return false;
    for (slice) |ch| {
        const ok = (ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f');
        if (!ok) return false;
    }
    return true;
}

pub fn isSafeHeaderValue(slice: []const u8) bool {
    if (slice.len == 0 or slice.len > 128) return false;
    for (slice) |ch| {
        if (ch < 0x21 or ch > 0x7e) return false;
    }
    return true;
}

pub fn isSafeToken(slice: []const u8) bool {
    if (slice.len == 0 or slice.len > 4096) return false;
    for (slice) |ch| {
        if (ch < 0x21 or ch > 0x7e) return false;
    }
    return true;
}

pub fn isSafeField(slice: []const u8) bool {
    if (slice.len > 256) return false;
    for (slice) |ch| {
        if (ch < 0x20 or ch == 0x7f) return false;
    }
    return true;
}

pub fn parsePushMessage(data: []const u8) ?Event {
    const Payload = struct {
        seq: ?i64 = null,
        sha: ?[]const u8 = null,
        repo: ?[]const u8 = null,
        ref: ?[]const u8 = null,
    };
    var scratch: [16384]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&scratch);
    const parsed = std.json.parseFromSlice(Payload, fba.allocator(), data, .{
        .ignore_unknown_fields = true,
    }) catch return null;

    const sha = parsed.value.sha orelse return null;
    if (!isValidSha(sha)) return null;

    var ev: Event = .{ .sha = undefined };
    @memcpy(&ev.sha, sha);

    if (parsed.value.seq) |seq| {
        if (seq < 0) return null;
        if (std.fmt.bufPrint(&ev.id_buf, "{d}", .{seq})) |s| {
            ev.id_len = s.len;
        } else |_| return null;
    }

    if (parsed.value.repo) |r| {
        if (!isSafeField(r)) return null;
        @memcpy(ev.repo_buf[0..r.len], r);
        ev.repo_len = r.len;
    }

    if (parsed.value.ref) |rf| {
        if (!isSafeField(rf)) return null;
        @memcpy(ev.ref_buf[0..rf.len], rf);
        ev.ref_len = rf.len;
    }

    return ev;
}

test "validates 40-char lowercase hex sha" {
    try std.testing.expect(isValidSha("0123456789abcdef0123456789abcdef01234567"));
    try std.testing.expect(!isValidSha("0123456789ABCDEF0123456789abcdef01234567"));
    try std.testing.expect(!isValidSha("short"));
    try std.testing.expect(!isValidSha("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"));
}

test "parses websocket push json with integer seq cursor" {
    const msg =
        "{\"seq\":42,\"slug\":\"ai-skills\",\"repo\":\"meatcar/ai-skills\"," ++
        "\"ref\":\"refs/heads/main\",\"sha\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"," ++
        "\"delivery\":\"d-1\",\"receivedAt\":\"2026-12-16T20:00:00Z\"}";
    const ev = parsePushMessage(msg) orelse return error.ExpectedEvent;
    try std.testing.expectEqualStrings("42", ev.id());
    try std.testing.expectEqualStrings("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", &ev.sha);
    try std.testing.expectEqualStrings("meatcar/ai-skills", ev.repo());
    try std.testing.expectEqualStrings("refs/heads/main", ev.ref());
}

test "falls back to sha when seq is absent and rejects invalid frames" {
    const msg =
        "{\"repo\":\"meatcar/dots\",\"sha\":\"cccccccccccccccccccccccccccccccccccccccc\"}";
    const ev = parsePushMessage(msg) orelse return error.ExpectedEvent;
    try std.testing.expectEqualStrings("cccccccccccccccccccccccccccccccccccccccc", ev.id());
    try std.testing.expectEqualStrings("meatcar/dots", ev.repo());
    try std.testing.expectEqualStrings("", ev.ref());

    try std.testing.expect(parsePushMessage("pong") == null);
    try std.testing.expect(parsePushMessage("{\"seq\":-1,\"sha\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}") == null);
    try std.testing.expect(parsePushMessage("{\"seq\":1,\"sha\":\"bad\"}") == null);
}
