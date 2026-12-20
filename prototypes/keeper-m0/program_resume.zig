const std = @import("std");

pub const Report = struct {
    pid: i32,
    timestamp: i64,
    // NUL-delimited cwd (empty when omitted), then argv. Empty data clears this owner.
    data: []const u8,
};

fn number(comptime T: type, value: []const u8) ?T {
    if (value.len == 0 or value[0] == '0') return null;
    for (value) |b| if (!std.ascii.isDigit(b)) return null;
    return std.fmt.parseInt(T, value, 10) catch null;
}

fn field(body: []const u8, name: []const u8) ?[]const u8 {
    var pairs = std.mem.splitScalar(u8, body, ':');
    while (pairs.next()) |pair| {
        const parts = std.mem.cutScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, parts[0], name)) return parts[1];
    }
    return null;
}

fn decode(value: []const u8, space: []u8) ?usize {
    const decoder = if (std.mem.endsWith(u8, value, "=")) std.base64.standard.Decoder else std.base64.standard_no_pad.Decoder;
    const n = decoder.calcSizeForSlice(value) catch return null;
    if (n >= space.len) return null;
    decoder.decode(space[0..n], value) catch return null;
    const view = std.unicode.Utf8View.init(space[0..n]) catch return null;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| if (cp < 32 or (cp >= 127 and cp <= 159)) return null;
    space[n] = 0;
    return n;
}

fn command(body: []const u8, out: []u8) ?[]const u8 {
    var pairs = std.mem.splitScalar(u8, body, ':');
    while (pairs.next()) |pair| {
        const parts = std.mem.cutScalar(u8, pair, '=') orelse return null;
        if (parts[0].len == 0 or std.mem.eql(u8, parts[0], "mac")) return null;
        for (parts[0]) |b| if (!std.ascii.isLower(b)) return null;
        for (parts[1]) |b| if (!std.ascii.isAlphanumeric(b) and std.mem.indexOfScalar(u8, "_.,+/=-", b) == null) return null;
        const before = body[0 .. @intFromPtr(pair.ptr) - @intFromPtr(body.ptr)];
        if (field(before, parts[0]) != null) return null;
    }
    if (field(body, "need")) |need| {
        var keys = std.mem.splitScalar(u8, need, ',');
        while (keys.next()) |key| {
            for ([_][]const u8{ "pid", "time", "mac", "argv", "cwd", "clear", "need" }) |known| {
                if (std.mem.eql(u8, known, key)) break;
            } else return null;
        }
    }
    const args = field(body, "argv") orelse return null;
    if (field(body, "clear") != null) return null;
    const cwd = field(body, "cwd");
    var used = decode(cwd orelse "", out) orelse return null;
    if (cwd != null and out[0] != '/') return null;
    used += 1;
    var it = std.mem.splitScalar(u8, args, ',');
    var count: usize = 0;
    while (it.next()) |arg| {
        const n = decode(arg, out[used..]) orelse return null;
        const text = out[used..][0..n];
        if (count == 0 and (n == 0 or (text[0] != '/' and (text[0] == '-' or std.mem.indexOfScalar(u8, text, '/') != null)))) return null;
        used += n + 1;
        count += 1;
        if (count > 64) return null;
    }
    return out[0..used];
}

// An unauthenticated, incomplete, or stale report has no effect. Once authenticated,
// a rejected replacement and an explicit clear both invalidate the previous command.
pub fn parse(body: []const u8, token: []const u8, now: i64, out: []u8) ?Report {
    if (body.len > 4096 or body.len < 69 or token.len < 22) return null;
    const end = body.len - 69;
    if (!std.mem.eql(u8, body[end .. end + 5], ":mac=")) return null;
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(body[0 .. end + 1]);
    hash.update(token);
    const expected = std.fmt.bytesToHex(hash.finalResult(), .lower);
    if (!std.crypto.timing_safe.eql([64]u8, expected, body[end + 5 ..][0..64].*)) return null;
    const fields = body[0..end];
    const time = number(i64, field(fields, "time") orelse return null) orelse return null;
    if (@abs(now - time) > 60) return null;
    const pid = number(i32, field(fields, "pid") orelse return null) orelse return null;
    return .{ .pid = pid, .timestamp = time, .data = command(fields, out) orelse "" };
}

test "published MAC verifies, preserves argv boundaries and ignores stale or foreign reports" {
    const body = "pid=74877:time=1795543200:argv=bnZpbQ==,LVM=,L2hvbWUvdXNlci8ubG9jYWwvc3RhdGUvbnZpbS9zZXNzaW9ucy84ZjJjMWQudmlt:mac=9dbb99bfb856749a87563839d7ce9062818d78cf25909db93f309e0cd3b1909b";
    var out: [4096]u8 = undefined;
    const report = parse(body, "dummy-token-replace-me", 1795543200, &out).?;
    try std.testing.expectEqualStrings("\x00nvim\x00-S\x00/home/user/.local/state/nvim/sessions/8f2c1d.vim\x00", report.data);
    try std.testing.expect(parse(body, "dummy-token-replace-me", 1795543261, &out) == null);
    try std.testing.expect(parse(body, "dummy-token-replace-no", 1795543200, &out) == null);
}

test "authenticated invalid replacements remove their owner, bad authentication cannot" {
    const token = "0123456789abcdef0123456789abcdef";
    const fixed = "pid=7:time=1795543200:";
    const invalid = [_][]const u8{
        "clear=1",           "argv=Lg==,YQ==:cwd=Lg==", "argv=Li9ydW4=",       "argv=LQ==",
        "argv=YQ==:clear=1", "argv=YQ==:need=unknown",  "argv=YQ==:argv=Yg==", "argv=YQ==,AA==",
        "argv=YQ==,woA=",    "argv=YQ==,3g==",          "argv=YQ=",
    };
    var out: [8192]u8 = undefined;
    var buffer: [4096]u8 = undefined;
    for (invalid) |fields| {
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update(fixed);
        hash.update(fields);
        hash.update(":");
        hash.update(token);
        const body = try std.fmt.bufPrint(&buffer, "{s}{s}:mac={s}", .{ fixed, fields, std.fmt.bytesToHex(hash.finalResult(), .lower) });
        const report = parse(body, token, 1795543260, &out).?;
        try std.testing.expectEqual(@as(i32, 7), report.pid);
        try std.testing.expectEqual(@as(usize, 0), report.data.len);
    }
}

test "optional padding, empty arguments, absolute cwd and unknown advisory keys" {
    var out: [4096]u8 = undefined;
    const fields = "pid=7:time=1:argv=YQ,,Yg==:cwd=L3RtcA:hint=x:need=cwd,argv";
    try std.testing.expectEqualStrings("/tmp\x00a\x00\x00b\x00", command(fields, &out).?);
}
