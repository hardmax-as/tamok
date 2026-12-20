const std = @import("std");
const text = @import("status_text.zig");

const esc = 0x1b;
const max_sequence_bytes = 4096;
const prefix = "7501;";
const capabilities = "\x1b]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth";

pub const Event = union(enum) {
    reply: []const u8, // Static protocol bytes only.
    report: []const u8, // Borrowed until the next byte enters the scanner.
    program_resume: []const u8,
    prompt,
    reset,
};

pub const Scanner = struct {
    const Mode = enum { ground, escape, osc, osc_escape, csi, csi_zero, string, string_escape };
    mode: Mode = .ground,
    payload: [max_sequence_bytes - 3]u8 = undefined,
    used: usize = 0,

    fn escape(self: *Scanner, byte: u8) ?Event {
        self.mode = switch (byte) {
            ']' => .osc,
            '[' => .csi,
            'P', 'X', '^', '_' => .string,
            esc => .escape,
            else => .ground,
        };
        self.used = 0;
        return if (byte == 'c') .reset else null;
    }

    fn finish(self: *Scanner, comptime term: []const u8) ?Event {
        self.mode = .ground;
        if (self.used + 2 + term.len > max_sequence_bytes) return null;
        const body = self.payload[0..self.used];
        if (std.mem.eql(u8, body, prefix ++ "?")) return .{ .reply = capabilities ++ term };
        if (std.mem.startsWith(u8, body, prefix)) return .{ .report = body[prefix.len..] };
        if (std.mem.startsWith(u8, body, "7577;")) return .{ .program_resume = body[5..] };
        if (std.mem.eql(u8, body, "133;A") or std.mem.startsWith(u8, body, "133;A;")) return .prompt;
        return null;
    }

    pub fn feed(self: *Scanner, byte: u8) ?Event {
        if (byte == 0x18 or byte == 0x1a) {
            self.mode = .ground;
            return null;
        }
        switch (self.mode) {
            .ground => if (byte == esc) {
                self.mode = .escape;
            },
            .escape => return self.escape(byte),
            .osc => switch (byte) {
                7 => return self.finish("\x07"),
                esc => self.mode = .osc_escape,
                else => if (self.used < self.payload.len) {
                    self.payload[self.used] = byte;
                    self.used += 1;
                } else {
                    self.used = self.payload.len + 1;
                },
            },
            .osc_escape => return if (byte == '\\') self.finish("\x1b\\") else self.escape(byte),
            .string => if (byte == esc) {
                self.mode = .string_escape;
            },
            .string_escape => self.mode = switch (byte) {
                '\\' => .ground,
                esc => .string_escape,
                else => .string,
            },
            .csi, .csi_zero => {
                if (byte == '0' and self.mode == .csi) {
                    self.mode = .csi_zero;
                } else {
                    self.mode = if (byte == esc) .escape else .ground;
                    if (byte == 'c') return .{ .reply = "\x1b[?62;22c" };
                }
            },
        }
        return null;
    }
};

const State = enum { idle, working, done, blocked, @"error", clear };
const Kind = enum { permission, question, auth };

fn isNameByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or switch (b) {
        '_', '.', '+', '-' => true,
        else => false,
    };
}

fn validId(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    var segments = std.mem.splitScalar(u8, id, '/');
    var depth: usize = 0;
    while (segments.next()) |segment| {
        depth += 1;
        if (depth > 8 or segment.len == 0 or segment.len > 32) return false;
        for (segment) |b| if (!isNameByte(b)) return false;
    }
    return true;
}

const Fields = struct {
    id: []const u8 = "",
    state: []const u8 = "",
    kind: []const u8 = "",
    app: []const u8 = "",
    progress: []const u8 = "",
    title: []const u8 = "",
    msg: []const u8 = "",

    fn parse(body: []const u8) ?Fields {
        if (!std.unicode.utf8ValidateSlice(body)) return null;
        var fields: Fields = .{};
        var address: ?[]const u8 = null;
        var iterator = std.mem.splitScalar(u8, body, ':');
        pairs: while (iterator.next()) |pair| {
            const parts = std.mem.cutScalar(u8, pair, '=') orelse continue;
            const key = std.mem.trim(u8, parts[0], " ");
            const value = std.mem.trim(u8, parts[1], " ");
            if (key.len == 0) continue;
            for (key) |b| if (!std.ascii.isLower(b)) continue :pairs;
            if (key.len > 16) return null;
            if (std.mem.eql(u8, key, "id")) {
                address = value;
                continue;
            }
            if (std.mem.eql(u8, key, "app") and value.len > 32) return null;
            if (std.mem.eql(u8, key, "title") and value.len > 256) return null;
            if (std.mem.eql(u8, key, "msg") and value.len > 2732) return null;
            for (value) |b| {
                if (!isNameByte(b) and b != ',' and b != '/' and b != '=') continue :pairs;
            }
            inline for (@typeInfo(Fields).@"struct".field_names) |name| {
                if (std.mem.eql(u8, key, name)) @field(fields, name) = value;
            }
        }
        if (address) |id| {
            if (!validId(id)) return null;
            fields.id = id;
        }
        return fields;
    }
};

pub const max_row_bytes = 2400;
pub const max_detail_bytes = max_row_bytes + 129;

fn Bytes(comptime capacity: usize) type {
    return struct {
        data: [capacity]u8 = undefined,
        len: u16 = 0,

        fn set(self: *@This(), bytes: []const u8) void {
            std.debug.assert(bytes.len <= capacity);
            @memcpy(self.data[0..bytes.len], bytes);
            self.len = @intCast(bytes.len);
        }

        fn get(self: *const @This()) []const u8 {
            return self.data[0..self.len];
        }
    };
}

const Entry = struct {
    id: Bytes(128),
    app: Bytes(32),
    title: Bytes(192),
    progress: Bytes(3),
    short_message: Bytes(512),
    long_slot: ?u8,
    state: State,
    kind: ?Kind,

    fn rank(entry: *const Entry) u8 {
        return switch (entry.state) {
            .blocked => 5,
            .working => 4,
            .@"error" => 3,
            .done => 2,
            .idle => 1,
            .clear => unreachable,
        };
    }
};

const max_records = 256;
const long_children = 64;
pub const Records = struct {
    // Only order[0..count] is live, oldest update first. The suffix holds
    // free slot numbers. Reordering moves indices, never payloads.
    entries: [max_records]Entry,
    order: [max_records]u8,
    count: usize,
    long_messages: [long_children + 1]Bytes(2048),
    children_in_use: u64,
    prompt_revision: u32,
    prompt_at: i64,
    prompt_agent: u8,

    pub fn init(self: *Records) void {
        // Leave payload pages untouched until a report actually needs them.
        self.count = 0;
        self.children_in_use = 0;
        self.prompt_revision = 0;
        self.prompt_at = 0;
        self.prompt_agent = 0;
        for (&self.order, 0..) |*slot, i| slot.* = @intCast(i);
    }

    fn find(self: *const Records, id: []const u8) ?usize {
        for (self.order[0..self.count], 0..) |slot, i| {
            if (std.mem.eql(u8, self.entries[slot].id.get(), id)) return i;
        }
        return null;
    }

    fn remove(self: *Records, i: usize) void {
        const slot = self.order[i];
        if (self.entries[slot].long_slot) |n| {
            if (n < long_children) self.children_in_use &= ~(@as(u64, 1) << @intCast(n));
        }
        self.count -= 1;
        std.mem.copyForwards(u8, self.order[i..self.count], self.order[i + 1 .. self.count + 1]);
        self.order[self.count] = slot;
    }

    fn clearSubtree(self: *Records, id: []const u8) bool {
        const before = self.count;
        var i = self.count;
        while (i > 0) {
            i -= 1;
            const path = self.entries[self.order[i]].id.get();
            if (id.len == 0 or (std.mem.startsWith(u8, path, id) and
                (path.len == id.len or path[id.len] == '/'))) self.remove(i);
        }
        return self.count != before;
    }

    pub fn clear(self: *Records) bool {
        self.prompt_agent = 0;
        return self.clearSubtree("");
    }

    pub fn endActive(self: *Records) bool {
        self.prompt_agent = 0;
        const before = self.count;
        var i = self.count;
        while (i > 0) {
            i -= 1;
            switch (self.entries[self.order[i]].state) {
                .blocked, .working => self.remove(i),
                else => {},
            }
        }
        return self.count != before;
    }

    fn keepMessage(self: *Records, entry: *Entry, msg: []const u8) void {
        entry.long_slot = null;
        if (msg.len > entry.short_message.data.len) {
            // Reserve the last full-length buffer for the root W contract.
            var slot: u8 = long_children;
            if (entry.id.len != 0) {
                if (self.children_in_use == std.math.maxInt(u64)) {
                    entry.short_message.set(text.prefix(msg, entry.short_message.data.len));
                    return;
                }
                slot = @intCast(@ctz(~self.children_in_use));
                self.children_in_use |= @as(u64, 1) << @intCast(slot);
            }
            self.long_messages[slot].set(msg);
            entry.long_slot = slot;
        } else entry.short_message.set(msg);
    }

    pub fn replace(self: *Records, body: []const u8) bool {
        const fields = Fields.parse(body) orelse return false;
        const state = std.meta.stringToEnum(State, fields.state) orelse return false;
        var title_buf: [192]u8 = undefined;
        var msg_buf: [2048]u8 = undefined;
        const title = text.decode(fields.title, &title_buf) catch return false;
        const msg = text.decode(fields.msg, &msg_buf) catch return false;
        self.prompt_agent = 0;
        if (state == .clear) return self.clearSubtree(fields.id);

        if (self.find(fields.id)) |i| self.remove(i) else if (self.count == max_records) self.remove(0);
        const entry = &self.entries[self.order[self.count]];
        self.count += 1;
        entry.id.set(fields.id);
        entry.state = state;
        entry.title.set(title);
        self.keepMessage(entry, msg);
        entry.kind = if (state == .blocked) std.meta.stringToEnum(Kind, fields.kind) else null;
        const app = for (fields.app) |b| {
            if (!isNameByte(b)) break "";
        } else fields.app;
        entry.app.set(app);
        if (self.count == 1 and fields.id.len == 0 and state == .idle and self.prompt_revision < std.math.maxInt(u32)) {
            self.prompt_agent = if (std.mem.eql(u8, app, "codex")) 2 else if (std.mem.eql(u8, app, "claude-code") or std.mem.eql(u8, app, "claude")) 1 else 0;
            self.prompt_revision += 1;
        }
        entry.progress.set(if (state == .blocked or state == .working) percent(fields.progress) else "");
        return true;
    }

    fn percent(value: []const u8) []const u8 {
        if (value.len == 0 or value.len > 3) return "";
        for (value) |b| if (!std.ascii.isDigit(b)) return "";
        return if ((std.fmt.parseInt(u8, value, 10) catch 255) <= 100) value else "";
    }

    fn effectiveApp(self: *const Records, entry: *const Entry) []const u8 {
        if (entry.app.len > 0) return entry.app.get();
        var path = entry.id.get();
        while (path.len > 0) {
            path = if (std.mem.cutScalarLast(u8, path, '/')) |parts| parts[0] else "";
            if (self.find(path)) |i| {
                const app = &self.entries[self.order[i]].app;
                if (app.len > 0) return app.get();
            }
        }
        return "";
    }

    fn row(self: *const Records, slot: u8, buffer: []u8, with_id: bool) []const u8 {
        const entry = &self.entries[slot];
        const msg = if (entry.long_slot) |n| self.long_messages[n].get() else entry.short_message.get();
        return std.fmt.bufPrint(buffer, "{s}{s}{s}\t{s}\t{s}\t{s}\t{s}\t{s}\n", .{
            if (with_id) entry.id.get() else "", if (with_id) "\t" else "",
            @tagName(entry.state),               if (entry.kind) |k| @tagName(k) else "",
            entry.progress.get(),                self.effectiveApp(entry),
            entry.title.get(),                   msg,
        }) catch unreachable; // Output buffers cover every validated field plus delimiters.
    }

    pub fn summary(self: *const Records, buffer: *[max_row_bytes]u8) []const u8 {
        if (self.count == 0) return "none\n";
        var best = self.order[0];
        for (self.order[1..self.count]) |slot| {
            if (self.entries[slot].rank() >= self.entries[best].rank()) best = slot;
        }
        return self.row(best, buffer, false);
    }

    pub fn detail(self: *const Records, index: u8, buffer: *[max_detail_bytes]u8) []const u8 {
        if (index >= self.count) return "none\n";
        return self.row(self.order[index], buffer, true);
    }
};

comptime {
    if (@sizeOf(Records) > 384 * 1024) @compileError("keeper status store exceeds 384 KiB");
}

test "exact OSC length for each terminator and recovery after overflow" {
    for ([_][]const u8{ "\x07", "\x1b\\" }) |term| {
        for ([_]usize{ 4095, 4096, 4097, 8192 }) |length| {
            var scanner: Scanner = .{};
            const start = "\x1b]7501;state=done:pad=";
            for (start) |b| try std.testing.expect(scanner.feed(b) == null);
            for (0..length - start.len - term.len) |_| try std.testing.expect(scanner.feed('x') == null);
            var event: ?Event = null;
            for (term) |b| event = scanner.feed(b);
            try std.testing.expect((event != null) == (length <= max_sequence_bytes));
            if (event) |e| try std.testing.expect(e == .report);
            for ("\x1b]7501;?") |b| try std.testing.expect(scanner.feed(b) == null);
            try std.testing.expect(scanner.feed(7).? == .reply);
        }
    }
}

test "root record owns display bytes and validates before replacement" {
    var record: Records = undefined;
    record.init();
    var buffer: [max_row_bytes]u8 = undefined;
    var body = "state=idle:state=blocked:kind=auth:app=tool:title=SGk:msg=YQ==".*;
    try std.testing.expect(record.replace(&body));
    @memset(&body, 'x');
    const expected = "blocked\tauth\t\ttool\tHi\ta\n";
    try std.testing.expectEqualStrings(expected, record.summary(&buffer));
    for ([_][]const u8{
        "state=clear:id=",                 "state=clear:id=a//b",  "state=clear:msg=A=B=",
        "state=clear:msg=/w==",            "state=clear:msg=wos=", "state=clear:title=Gw==",
        "state=clear:abcdefghijklmnopq=x", "state=unknown",
    }) |bad| {
        try std.testing.expect(!record.replace(bad));
        try std.testing.expectEqualStrings(expected, record.summary(&buffer));
    }
    try std.testing.expect(record.replace("garbage:state=done:msg=@@@:progress=80"));
    try std.testing.expect(!record.endActive());
    try std.testing.expectEqualStrings("done\t\t\t\t\t\n", record.summary(&buffer));
}
