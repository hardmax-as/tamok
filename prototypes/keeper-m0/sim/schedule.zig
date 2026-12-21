// One seeded scenario for the keeper simulator: the launch form, the viewer connections with their requests and
// faults, and the PTY output. Times are simulated milliseconds; an action's time is the earliest it is sent.
const std = @import("std");
const Random = std.Random;

pub const never: i64 = 1 << 52;
pub const Action = struct { at: i64, bytes: []const u8 };
/// Mirrors the keeper's viewer modes that a connection in the model can be in.
pub const Mode = enum { verifying, connecting, screen, keyboard, watch, input, status };
pub const Role = enum { screen, attach, watch, oneshot, keyboard, submit, status, garbage };
pub const Launch = enum { managed_shell, sized_shell };

/// Connections over a run, including one that is refused because all six viewer slots are busy.
pub const max_peers = 14;
/// The keeper's viewer slots (keeper.zig `viewer_count`).
pub const viewer_slots = 6;
/// Faults (partial reads and writes, EAGAIN, slow readers) stop here; the final keyboard turn starts after it.
pub const settle_at: i64 = 600;
pub const final_opens: i64 = settle_at + 100;
/// The keeper's fixed reply to a primary device attributes query (program_status.zig).
pub const da_query = "\x1b[c";
pub const da_reply = "\x1b[?62;22c";

pub const Peer = struct {
    role: Role = .screen,
    opens: i64 = 0,
    closes: i64 = never,
    slow: bool = false,
    /// Reads nothing for a long time before the settle point, so its backlog can pass the keeper's FIFO.
    stalled: bool = false,
    /// The host's identity check on this connection (io.h `verified_host`).
    verified: bool = true,
    // Model state.
    mode: Mode = .connecting,
    accepted: bool = false,
    closed: bool = false,
    rejected: bool = false,
    noticed: bool = false,
    wants_notice: bool = false,
    should_close: bool = false,
    /// A resize owes this screen viewer the whole grid again from this time, after the bytes already owed to it.
    repaint_at: ?i64 = null,
    /// The end in `expected` of the last repaint.
    repaint_end: usize = 0,
    repaint_begin: usize = 0,
    repaint_cut: bool = false,
    repaint_update: bool = false,
    /// The viewer named the grid's width as its own, below the limit.
    same_width: bool = false,
    read_at: i64 = 0,
    write_at: i64 = 0,
    // The script.
    actions: [16]Action = undefined,
    count: usize = 0,
    next: usize = 0,
    offset: usize = 0,
    frames: [160]u8 = undefined,
    framed: usize = 0,
    /// The socket's send buffer. io.c sets 16384 at accept; `send_preview` raises it to len + room.
    cap: usize = 16384,
    // Bytes accepted by the simulated socket and by the independent receiver.
    pipe: [80 * 1024]u8 = undefined,
    filled: usize = 0,
    read_by: i64 = never,
    expected: [256 * 1024]u8 = undefined,
    end: usize = 0,
    received: usize = 0,

    /// Copies request bytes into the connection's own storage, so actions stay valid.
    pub fn keep(p: *Peer, bytes: []const u8) []const u8 {
        std.debug.assert(bytes.len <= p.frames.len - p.framed);
        const kept = p.frames[p.framed..][0..bytes.len];
        @memcpy(kept, bytes);
        p.framed += bytes.len;
        return kept;
    }

    pub fn queue(p: *Peer, at: i64, bytes: []const u8) void {
        std.debug.assert(p.count < p.actions.len);
        p.actions[p.count] = .{ .at = at, .bytes = p.keep(bytes) };
        p.count += 1;
    }

    pub fn append(p: *Peer, bytes: []const u8) void {
        std.debug.assert(bytes.len <= p.expected.len - p.end);
        @memcpy(p.expected[p.end..][0..bytes.len], bytes);
        p.end += bytes.len;
    }

    /// The program's output for a screen viewer. When it does not fit behind a repaint, it replaces what is left of
    /// that repaint, and a new one is owed at `again`.
    pub fn stream(p: *Peer, bytes: []const u8, fifo: usize, cut_repaint: []const u8, longest: usize, again: i64) void {
        const sent = p.received + p.filled;
        if (p.backlog() + bytes.len > fifo and p.repaint_end > sent + longest) {
            const rest = p.end - p.repaint_end;
            const cut = if (sent > p.repaint_begin) cut_repaint else "";
            std.mem.copyForwards(u8, p.expected[sent + cut.len ..][0..rest], p.expected[p.repaint_end..p.end]);
            @memcpy(p.expected[sent..][0..cut.len], cut);
            if (cut.len != 0) p.repaint_cut = true;
            p.end = sent + cut.len + rest;
            p.repaint_end = 0;
            p.repaint_at = again;
        }
        p.append(bytes);
    }

    /// Bytes the keeper owes this viewer that have not reached its socket: its FIFO's content.
    pub fn backlog(p: *const Peer) usize {
        return p.end -| p.received -| p.filled;
    }
};

pub const Chunk = struct { at: i64, start: usize, len: usize };

pub const Scenario = struct {
    launch: Launch = .managed_shell,
    peer_count: usize = 0,
    chunks: [24]Chunk = undefined,
    chunk_count: usize = 0,
    text: [160 * 1024]u8 = undefined,
    text_len: usize = 0,
    /// Offsets just after each DA query in `text`, where the keeper starts owing a reply.
    query_ends: [64]usize = undefined,
    query_count: usize = 0,

    fn add(s: *Scenario, bytes: []const u8) void {
        const n = @min(bytes.len, s.text.len - s.text_len);
        @memcpy(s.text[s.text_len..][0..n], bytes[0..n]);
        s.text_len += n;
    }
};

pub fn jitter(r: Random, max: u32) i64 {
    return r.uintLessThan(u32, max);
}

fn frame(command: u8, a: u8, b: u8) [4]u8 {
    return .{ 1, command, a, b };
}

fn header(command: u8, length: u16) [4]u8 {
    var bytes = [4]u8{ 1, command, 0, 0 };
    std.mem.writeInt(u16, bytes[2..4], length, .big);
    return bytes;
}

fn size(r: Random) [2]u8 {
    // One in ten sizes is outside io.c's bounds (1..160 columns, 1..64 rows) and must be refused.
    if (r.uintLessThan(u8, 10) == 0) return if (r.boolean()) .{ 0, 8 } else .{ 161, 8 };
    return .{ 16 + r.uintLessThan(u8, 64), 5 + r.uintLessThan(u8, 20) };
}

fn letter(r: Random) u8 {
    return 'a' + r.uintLessThan(u8, 26);
}

fn script(p: *Peer, r: Random) void {
    const t = p.opens;
    switch (p.role) {
        .screen => {
            p.queue(t, &frame('A', 0, 0));
            if (r.boolean()) {
                p.queue(t + 10, &frame('G', 0, 0));
                const s = size(r);
                if (r.boolean()) p.queue(t + 20, &frame('R', s[0], s[1]));
                p.queue(t + 25, &frame('I', letter(r), 0));
            }
        },
        .attach => {
            const s = size(r);
            p.queue(t, &frame('L', s[0], s[1]));
            p.queue(t + 15, &frame('I', letter(r), 0));
            if (r.boolean()) {
                const s2 = size(r);
                p.queue(t + 30, &frame('R', s2[0], s2[1]));
            }
        },
        .watch => {
            p.queue(t, &frame('S', 0, 1));
            const n = 1 + r.uintLessThan(u8, 3);
            for (0..n) |k| p.queue(t + 40 * @as(i64, @intCast(k + 1)) + jitter(r, 20), &frame('S', 0, 0));
        },
        .oneshot => p.queue(t, &frame('S', 0, 0)),
        .keyboard => keyboard(p, r, t),
        .submit => {
            var payload: [40]u8 = undefined;
            const n = 1 + r.uintLessThan(usize, payload.len);
            for (payload[0..n]) |*b| b.* = letter(r);
            p.queue(t, &header('C', @intCast(n)));
            p.queue(t + 5, payload[0..n]);
        },
        .status => p.queue(t, &frame('W', 1, 0)),
        // A protocol version the keeper does not speak: it must close the connection.
        .garbage => p.queue(t, &.{ 2, letter(r), r.int(u8), r.int(u8) }),
    }
}

fn keyboard(p: *Peer, r: Random, t: i64) void {
    var payload: [6]u8 = undefined;
    const n = 1 + r.uintLessThan(usize, payload.len);
    for (payload[0..n]) |*b| b.* = letter(r);
    p.queue(t, &frame('J', 0, r.uintLessThan(u8, 2)));
    p.queue(t + 8, &header('I', @intCast(n)));
    p.queue(t + 8, payload[0..n]);
    p.queue(t + 20, &frame('S', 0, 0));
}

/// Roles that stay connected until the keeper exits unless the scenario closes them.
fn lingers(role: Role) bool {
    return role == .watch or role == .status;
}

/// Roles that can hold input (a G, L, J or C grant) close before the final keyboard connection opens.
fn holdsInput(role: Role) bool {
    return switch (role) {
        .screen, .attach, .keyboard, .submit => true,
        else => false,
    };
}

pub fn arrange(s: *Scenario, peers: *[max_peers]Peer, r: Random) void {
    s.* = .{ .launch = if (r.uintLessThan(u8, 5) == 0) .sized_shell else .managed_shell };
    const count = 4 + r.uintLessThan(usize, max_peers - 4);
    const big = r.uintLessThan(u8, 6) == 0;
    const roles = [_]Role{ .screen, .screen, .attach, .watch, .oneshot, .keyboard, .keyboard, .submit, .status, .garbage };
    // The final keyboard connection needs a free slot, so at most five connections stay open to the end.
    var lingering: usize = 0;
    for (peers[0 .. count - 1]) |*p| {
        p.* = .{ .role = roles[r.uintLessThan(usize, roles.len)], .opens = jitter(r, @intCast(settle_at - 150)) };
        p.verified = r.uintLessThan(u8, 10) != 0;
        p.slow = r.uintLessThan(u8, 4) == 0;
        if (holdsInput(p.role)) {
            p.closes = p.opens + 40 + jitter(r, 110);
        } else if (r.uintLessThan(u8, 3) == 0 or (lingers(p.role) and lingering == viewer_slots - 1)) {
            p.closes = p.opens + 20 + jitter(r, 200);
        }
        if (lingers(p.role) and p.closes == never) lingering += 1;
        script(p, r);
    }
    if (big) {
        // A stalled screen viewer during a large burst: its backlog passes the keeper's 64 KiB FIFO.
        const p = &peers[0];
        p.* = .{ .role = .screen, .opens = jitter(r, 50), .slow = true, .stalled = true };
        script(p, r);
        p.closes = p.opens + 40 + jitter(r, 110);
    }
    // After the faults stop, a fresh connection must get the keyboard and deliver its turn.
    const last = &peers[count - 1];
    last.* = .{ .role = .keyboard, .opens = final_opens };
    keyboard(last, r, final_opens);
    s.peer_count = count;
    output(s, r, big);
}

fn output(s: *Scenario, r: Random, big: bool) void {
    const chunks = 6 + r.uintLessThan(usize, 12);
    for (0..chunks) |k| {
        const start = s.text_len;
        const lines = if (big and k == 1) 2200 + r.uintLessThan(usize, 600) else 1 + r.uintLessThan(usize, 12);
        for (0..lines) |_| line(s, r);
        const at = @divTrunc(settle_at * @as(i64, @intCast(k)), @as(i64, @intCast(chunks))) + jitter(r, 30);
        s.chunks[k] = .{ .at = at, .start = start, .len = s.text_len - start };
    }
    s.chunk_count = chunks;
}

fn line(s: *Scenario, r: Random) void {
    const pieces = [_][]const u8{ "\x1b[31m", "\x1b[32;1m", "\x1b[0m", "\x1b[7m", "\x1b[K", "\x1b[3;5H", "界", "e\u{301}", "\t" };
    const n = r.uintLessThan(usize, 70);
    for (0..n) |_| {
        const roll = r.uintLessThan(u8, 20);
        if (roll == 0) {
            s.add(pieces[r.uintLessThan(usize, pieces.len)]);
        } else {
            s.add(&.{' ' + r.uintLessThan(u8, 95)});
        }
    }
    if (r.uintLessThan(u8, 30) == 0 and s.query_count < s.query_ends.len) {
        s.add(da_query);
        s.query_ends[s.query_count] = s.text_len;
        s.query_count += 1;
    }
    if (r.uintLessThan(u8, 60) == 0) s.add("\x1b[H\x1b[2J");
    s.add("\r\n");
}
