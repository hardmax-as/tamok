// The keeper's real event loop (keeper.runObserved) against an in-memory io.h, linked in place of Darwin io.c.
// A seeded scenario (sim/schedule.zig) drives viewer connections and PTY output with partial reads and writes,
// EAGAIN, slow and stalled readers and abrupt closes until `settle_at`, then without faults. A model of the
// documented protocol predicts every byte each viewer must receive; a second libghostty-vt terminal (sim/vt.c)
// provides the screen contents. The model never reads production state to decide who owns input.
const std = @import("std");
const keeper = @import("keeper.zig");
const history = @import("history.zig");
const io = @import("io.zig");
const status = @import("program_status.zig");
const sched = @import("sim/schedule.zig");
const Peer = sched.Peer;
const never = sched.never;
const settle_at = sched.settle_at;

extern fn sim_grid_init() void;
extern fn sim_grid_free() void;
extern fn sim_feed([*]const u8, c_int) void;
extern fn sim_reference_feed([*]const u8, c_int) void;
extern fn sim_reference_resize(c_int, c_int) void;
extern fn sim_reference_snapshot([*]u8, c_int) c_int;
extern fn sim_reference_repaint([*]u8, c_int, bool) c_int;
extern fn sim_reference_size() c_uint;
extern fn sim_reference_grid([*]u8, c_int, *u8, *u8) c_int;

/// A screen viewer whose backlog passes this is detached (keeper.zig `appendOutput`).
const fifo_bytes = @sizeOf(keeper.OutputBuffer);
const viewer_slots = sched.viewer_slots;
const fd_base = 10;
const answer_base = fd_base + sched.max_peers;

const State = struct {
    prng: std.Random.DefaultPrng,
    now: i64 = 0,
    steps: u32 = 0,
    scenario: sched.Scenario = undefined,
    peers: [sched.max_peers]Peer = undefined,
    owner: ?usize = null,
    selected: ?usize = null,
    accepting: usize = 0,
    /// The owner's bytes on their way to the PTY: a screen I byte, a keyboard payload or a paste.
    input: []const u8 = "",
    /// The PTY had no room for the owner's screen I byte. The keeper holds it and reads nothing more from the
    /// owner until the PTY takes it.
    input_held: bool = false,
    turns: [sched.max_peers]usize = @splat(0),
    chunk: usize = 0,
    chunk_offset: usize = 0,
    read_at: i64 = 0,
    queries_seen: usize = 0,
    /// Reply bytes the keeper owes the PTY for the DA queries it has read, in order.
    reply_due: usize = 0,
    reply_offset: usize = 0,
    pty_write_at: i64 = 0,
    eof: bool = false,
    failure: ?anyerror = null,
    fail_step: u32 = 0,
    fail_ms: i64 = 0,

    fn random(s: *State) std.Random {
        return s.prng.random();
    }

    fn fail(s: *State, err: anyerror) void {
        if (s.failure != null) return;
        s.failure = err;
        s.fail_step = s.steps;
        s.fail_ms = s.now;
    }

    fn faults(s: *const State) bool {
        return s.now < settle_at;
    }

    fn notices(s: *State) void {
        for (s.peers[0..s.scenario.peer_count]) |*p| {
            if (p.closed or !p.wants_notice or p.noticed) continue;
            p.append(&.{ 1, 'U', 0, 0 });
            p.noticed = true;
        }
    }
};

var state: State = undefined;
var tracing = false;
var scratch: [8 + 65536]u8 = undefined;

fn trace(comptime fmt: []const u8, args: anytype) void {
    if (tracing) std.debug.print("{d:>5} " ++ fmt ++ "\n", .{state.now} ++ args);
}

/// With --trace, the first difference between what the keeper sent and what the model expected.
fn traceDiff(id: usize, actual: []const u8, expected: []const u8) void {
    if (!tracing) return;
    const at = std.mem.indexOfDiff(u8, actual, expected) orelse return;
    const from = at -| 24;
    trace("peer {d} differs at byte {d} of {d} sent, {d} expected", .{ id, at, actual.len, expected.len });
    trace("  sent     {f}", .{std.ascii.hexEscape(actual[from..@min(actual.len, at + 40)], .upper)});
    trace("  expected {f}", .{std.ascii.hexEscape(expected[from..@min(expected.len, at + 40)], .upper)});
}

fn index(fd: c_int) usize {
    std.debug.assert(fd >= fd_base and fd < fd_base + sched.max_peers);
    return @intCast(fd - fd_base);
}

fn peer(fd: c_int) *Peer {
    return &state.peers[index(fd)];
}

fn jitter(max: u32) i64 {
    return sched.jitter(state.random(), max);
}

/// io.c `resize_grid` rejects these before touching the grid.
fn validSize(cols: u8, rows: u8) bool {
    return cols >= 1 and rows >= 1 and cols <= 160 and rows <= 64;
}

fn close(p: *Peer) void {
    p.should_close = true;
}

fn gridReply(p: *Peer) void {
    scratch[0..2].* = .{ 1, 'S' };
    const n = sim_reference_grid(scratch[8..].ptr, scratch.len - 8, &scratch[2], &scratch[3]);
    if (n < 0) return state.fail(error.ReferenceGrid);
    std.mem.writeInt(u32, scratch[4..8], @intCast(n), .big);
    p.append(scratch[0 .. 8 + @as(usize, @intCast(n))]);
    p.noticed = false;
}

fn activeGrid(p: *Peer) void {
    var cols: u8 = undefined;
    var rows: u8 = undefined;
    const n = sim_reference_grid(&scratch, scratch.len, &cols, &rows);
    if (n < 0) return state.fail(error.ReferenceGrid);
    p.append(scratch[0..@intCast(n)]);
}

/// Resizes the reference. Every other screen viewer is owed a repaint when that changed the grid.
fn resize(id: usize, cols: u8, rows: u8) void {
    const before = sim_reference_size();
    sim_reference_resize(cols, rows);
    if (sim_reference_size() == before) return;
    for (state.peers[0..state.scenario.peer_count], 0..) |*p, other| {
        if (other != id and p.mode == .screen and !p.closed) {
            p.repaint_at = state.now + keeper.repaint_ms;
            p.same_width = false;
        }
    }
}

/// Before each poll the keeper repaints the viewers whose time has come and that have nothing queued.
fn repaints() void {
    if (state.eof) return;
    for (state.peers[0..state.scenario.peer_count]) |*p| {
        if (state.now < p.repaint_at orelse never or p.closed or p.backlog() != 0) continue;
        const n = sim_reference_repaint(&scratch, fifo_bytes, p.same_width);
        if (n == io.repaint_later) continue;
        p.repaint_at = null;
        if (n < 0) {
            if (p.repaint_cut) close(p);
            continue;
        }
        p.repaint_cut = false;
        p.repaint_begin = p.end;
        p.repaint_update = std.mem.startsWith(u8, scratch[0..@intCast(n)], keeper.begin_update);
        p.append(scratch[0..@intCast(n)]);
        p.repaint_end = p.end;
    }
}

// Model the documented operations at the instant the last request byte crosses the bus.
fn command(id: usize, bytes: []const u8) void {
    const p = &state.peers[id];
    trace("peer {d} request {d} {c} {d} {d} in {s} owner {?d}", .{ id, bytes[0], bytes[1], bytes[2], bytes[3], @tagName(p.mode), state.owner });
    if (bytes[0] != 1) return close(p);
    switch (p.mode) {
        .connecting => connecting(id, p, bytes),
        .screen => screen(id, p, bytes),
        .keyboard => switch (bytes[1]) {
            'S' => if (bytes[2] == 0 and bytes[3] == 0) gridReply(p) else close(p),
            'I' => {
                const n = std.mem.readInt(u16, bytes[2..4], .big);
                if (n == 0 or n > 8192) close(p);
            },
            else => close(p),
        },
        .watch => if (bytes[1] == 'S' and bytes[2] == 0 and bytes[3] == 0) gridReply(p) else close(p),
        // A status watch is read-only; an input grant takes only its payload.
        .verifying => unreachable,
        .status, .input => close(p),
    }
}

fn connecting(id: usize, p: *Peer, bytes: []const u8) void {
    switch (bytes[1]) {
        'A' => {
            if (state.scenario.launch == .sized_shell) return close(p);
            // The keeper formats the snapshot into the viewer's FIFO and closes the viewer when it does not fit.
            const n = sim_reference_snapshot(&scratch, fifo_bytes);
            if (n < 0) return close(p);
            p.mode = .screen;
            p.append(scratch[0..@intCast(n)]);
        },
        'L' => {
            // Terminal attach (#238): input and geometry in one turn, refused while anyone holds input.
            if (!p.verified) return close(p);
            if (state.owner != null) {
                p.append(&.{ 1, 'B', 0, 0 });
                return close(p);
            }
            if (!validSize(bytes[2], bytes[3])) return close(p);
            resize(id, bytes[2], bytes[3]);
            state.owner = id;
            p.mode = .screen;
            p.same_width = bytes[2] < 160;
            p.append(&.{ 1, 'G', 0, 0 });
            activeGrid(p);
            // A command from the controlling screen viewer notifies watchers, as a resize does.
            state.notices();
        },
        'S' => {
            if (bytes[2] == 0 and bytes[3] == 1) {
                p.mode = .watch;
                p.wants_notice = true;
                gridReply(p);
            } else if (bytes[2] == 0 and bytes[3] == 0) {
                gridReply(p);
                close(p); // One frozen grid, then EOF.
            } else close(p);
        },
        'J' => {
            if (bytes[2] != 0 or bytes[3] > 1 or !p.verified) return close(p);
            if (state.owner != null) {
                p.append(&.{ 1, 'B', 0, 0 });
                return close(p);
            }
            state.owner = id;
            p.mode = .keyboard;
            p.wants_notice = bytes[3] == 1;
            p.append(&.{ 1, 'G', 0, 0 });
        },
        'C' => {
            const n = std.mem.readInt(u16, bytes[2..4], .big);
            if (n == 0 or n > 1023 or state.owner != null or !p.verified) return close(p);
            state.owner = id;
            p.mode = .input;
            p.append(&.{ 1, 'G', 0, 0 });
        },
        'W' => {
            if (bytes[2] != 1 or bytes[3] != 0) return close(p);
            p.append("screen-v1\n");
            var record: status.Records = undefined;
            record.init();
            var row: [status.max_row_bytes]u8 = undefined;
            p.append(record.summary(&row));
            p.mode = .status;
        },
        else => close(p),
    }
}

fn screen(id: usize, p: *Peer, bytes: []const u8) void {
    switch (bytes[1]) {
        'G' => {
            if (state.owner) |owner| {
                if (owner != id) return close(p);
            } else {
                if (state.scenario.launch == .managed_shell and !p.verified) return close(p);
                state.owner = id;
            }
        },
        'R' => if (state.owner == id) {
            p.same_width = validSize(bytes[2], bytes[3]) and bytes[2] < 160;
            if (validSize(bytes[2], bytes[3])) resize(id, bytes[2], bytes[3]);
            p.repaint_at = state.now + keeper.repaint_ms;
        },
        'I' => {
            if (state.owner != id or bytes[3] != 0) return close(p);
            state.input = bytes[2..3];
        },
        else => return close(p),
    }
    state.notices();
}

fn receive(fd: c_int, dest: [*]u8, cap: usize, is_frame: bool) c_int {
    const id = index(fd);
    const p = peer(fd);
    if (state.input_held and state.owner == id) {
        state.fail(error.ReadPastHeldKey);
        return -1;
    }
    if (state.now >= p.closes) return -1;
    if (!p.accepted or p.closed or p.next >= p.count) {
        state.fail(error.UnexpectedRead);
        return -1;
    }
    const request = p.actions[p.next];
    const limit = @min(cap, request.bytes.len - p.offset);
    const n = if (state.faults()) 1 + state.random().uintLessThan(usize, limit) else limit;
    @memcpy(dest[0..n], request.bytes[p.offset..][0..n]);
    p.offset += n;
    p.read_at = state.now + 1 + jitter(4);
    if (p.offset == request.bytes.len) {
        if (is_frame) command(id, request.bytes) else state.input = request.bytes;
        p.next += 1;
        p.offset = 0;
    } else if (is_frame and p.mode == .screen) {
        // The keeper notices after every screen-viewer read it keeps, even part of a frame ("An extra notice
        // costs one snapshot"), though the documented triggers are output and a resize.
        state.notices();
    }
    return @intCast(n);
}

export fn read_frame(fd: c_int, frame: [*]u8, used: c_int) c_int {
    const n = receive(fd, frame + @as(usize, @intCast(used)), @intCast(4 - used), true);
    return if (n < 0) n else used + n;
}

export fn read_payload(fd: c_int, bytes: [*]u8, cap: c_int) c_int {
    return receive(fd, bytes, @intCast(cap), false);
}

export fn write_pty(bytes: [*]const u8, len: c_int) c_int {
    const n: usize = @intCast(len);
    const id = state.selected orelse {
        // The keeper polls the PTY for room only while it holds a key and owes no terminal reply.
        if (state.input_held and state.reply_due == 0) return writeHeldKey(bytes[0..n]);
        // The keeper's pending reply to a DA query, in order and never more than it owes.
        const want = sched.da_reply;
        if (state.reply_due == 0 or n > want.len - state.reply_offset or
            !std.mem.eql(u8, bytes[0..n], want[state.reply_offset..][0..n]))
        {
            state.fail(error.TerminalReplyOrder);
            return -1;
        }
        const wrote = if (state.faults()) state.random().uintLessThan(usize, n + 1) else n;
        state.reply_offset = (state.reply_offset + wrote) % want.len;
        state.reply_due -= wrote;
        state.pty_write_at = state.now + if (state.faults()) 1 + jitter(4) else 0;
        return @intCast(wrote);
    };
    const p = &state.peers[id];
    if (state.owner != id or p.closed or state.now >= p.closes or
        state.input.len == 0 or !std.mem.eql(u8, state.input, bytes[0..n]))
    {
        state.fail(error.InputOwnershipOrOrder);
        return -1;
    }
    if (state.faults() and p.mode == .screen and state.random().uintLessThan(u8, 8) == 0) {
        // A child busy redrawing reads no input, so its input queue is full.
        trace("hold key of peer {d}", .{id});
        state.input_held = true;
        state.pty_write_at = state.now + 1 + jitter(4);
        return 0;
    }
    state.input = "";
    if (state.faults() and p.mode == .keyboard and n > 1 and state.random().uintLessThan(u8, 8) == 0) {
        // A short PTY write closes the keyboard grant without retry.
        close(p);
        return @intCast(state.random().uintLessThan(usize, n));
    }
    state.turns[id] += 1;
    return len;
}

fn writeHeldKey(bytes: []const u8) c_int {
    const id = state.owner orelse {
        state.fail(error.HeldKeyWithoutOwner);
        return -1;
    };
    if (!std.mem.eql(u8, state.input, bytes)) {
        state.fail(error.InputOwnershipOrOrder);
        return -1;
    }
    if (state.faults() and state.random().uintLessThan(u8, 4) == 0) {
        state.pty_write_at = state.now + 1 + jitter(4);
        return 0;
    }
    state.input = "";
    state.input_held = false;
    state.turns[id] += 1;
    return 1;
}

export fn submit_text(bytes: [*]u8, len: c_int) c_int {
    const id = state.selected orelse {
        state.fail(error.InputWithoutSender);
        return 0;
    };
    const p = &state.peers[id];
    const n: usize = @intCast(len);
    if (state.owner != id or p.mode != .input or !std.mem.eql(u8, state.input, bytes[0..n])) {
        state.fail(error.InputOwnershipOrOrder);
        return 0;
    }
    state.input = "";
    const outcomes = [_]c_int{ 1, 1, 1, 0, -1 };
    const result: c_int = if (state.faults()) outcomes[state.random().uintLessThan(usize, outcomes.len)] else 1;
    if (result == 1) state.turns[id] += 1;
    p.append(&.{ 1, if (result == 1) 'T' else if (result == 0) 'F' else 'U', 0, 0 });
    close(p); // The ack ends the connection.
    return result;
}

export fn inject_display(_: [*]const u8, _: c_int) void {}

// The simulated kernel buffer is bounded separately from the keeper's FIFO. A write is not delivery: only a
// later receiver event consumes the bytes, against the model.
fn store(p: *Peer, bytes: []const u8) void {
    if (p.filled == 0) p.read_by = state.now + readDelay(p);
    @memcpy(p.pipe[p.filled..][0..bytes.len], bytes);
    p.filled += bytes.len;
}

fn readDelay(p: *const Peer) i64 {
    if (!state.faults()) return 1;
    if (p.stalled) return settle_at - state.now;
    return if (p.slow) 8 + jitter(17) else 1 + jitter(4);
}

export fn write_viewer(fd: c_int, bytes: [*]const u8, size: c_int) c_int {
    const p = peer(fd);
    if (state.now >= p.closes) return -1;
    const fault = state.faults();
    p.write_at = state.now + if (fault) 1 + jitter(4) else @as(i64, 0);
    if (fault and state.random().uintLessThan(u8, 5) == 0) return 0; // io.c maps EAGAIN to zero
    const cap: usize = if (p.slow and fault) 19 else p.cap;
    const room = cap -| p.filled;
    const bound = @min(@as(usize, @intCast(size)), room);
    if (bound == 0) return 0;
    const n = if (fault) 1 + state.random().uintLessThan(usize, bound) else bound;
    store(p, bytes[0..n]);
    return @intCast(n);
}

/// io.c: `write_viewer(fd, buf, size) == size`. A short write leaves its prefix on the wire and fails, and the
/// keeper then detaches the viewer.
export fn send_bytes(fd: c_int, bytes: [*]const u8, size: c_int) c_int {
    const p = peer(fd);
    trace("send peer {d} {d} bytes, filled {d}, cap {d}", .{ index(fd), size, p.filled, p.cap });
    if (state.now >= p.closes) return 0;
    const n: usize = @intCast(size);
    const room = p.cap -| p.filled;
    if (n > room) {
        if (room > 0) store(p, bytes[0..room]);
        close(p);
        return 0;
    }
    store(p, bytes[0..n]);
    return 1;
}

/// io.c raises SO_SNDBUF to `len + room` before the send, and the limit stays for later writes.
export fn send_preview(fd: c_int, bytes: [*]const u8, size: c_int, room: c_int) c_int {
    peer(fd).cap = @intCast(size + room);
    return send_bytes(fd, bytes, size);
}

fn drain(p: *Peer, n: usize) void {
    if (n > p.end - p.received or !std.mem.eql(u8, p.pipe[0..n], p.expected[p.received..][0..n])) {
        state.fail(error.ReceiverByteOrder);
        return;
    }
    p.received += n;
    std.mem.copyForwards(u8, p.pipe[0 .. p.filled - n], p.pipe[n..p.filled]);
    p.filled -= n;
    if (p.received > p.expected.len / 2) {
        std.mem.copyForwards(u8, p.expected[0 .. p.end - p.received], p.expected[p.received..p.end]);
        p.end -= p.received;
        p.repaint_end -|= p.received;
        p.repaint_begin -|= p.received;
        p.received = 0;
    }
    p.read_by = if (p.filled == 0) never else state.now + readDelay(p);
}

export fn close_fd(fd: c_int) void {
    if (fd >= answer_base) return; // The private admission result.
    const id = index(fd);
    const p = peer(fd);
    // After a recorded failure the keeper unwinds and closes every viewer; the model may be inconsistent by then.
    if (state.failure != null) {
        p.closed = true;
        return;
    }
    // Closes the model allows: its own request ended it, a full slot table or the identity check at accept,
    // a backlog past the FIFO, a keyboard turn behind an unwritten terminal reply, or its own scheduled close.
    const overflow = p.mode == .screen and p.backlog() > fifo_bytes;
    const behind_reply = p.mode == .keyboard and state.reply_due > 0;
    trace("close peer {d} mode {s} should_close {} rejected {} overflow {} closes {d} backlog {d}", .{ id, @tagName(p.mode), p.should_close, p.rejected, overflow, p.closes, p.backlog() });
    if (state.eof) {
        drain(p, p.filled);
        if (!p.should_close and !p.rejected and p.received != p.end) state.fail(error.FinalOutputLost);
    } else if (!(p.should_close or p.rejected or overflow or behind_reply or state.now >= p.closes)) {
        state.fail(error.HealthyViewerDropped);
    }
    p.closed = true;
    if (state.owner == id) {
        state.owner = null;
        // A held key goes with its viewer.
        state.input = "";
        state.input_held = false;
    }
}

export fn read_output(bytes: [*]u8, cap: c_int) c_int {
    const s = &state.scenario;
    if (state.chunk == s.chunk_count) {
        state.eof = true;
        return 0;
    }
    if (state.faults() and state.random().uintLessThan(u8, 7) == 0) {
        state.read_at = state.now + 3;
        return io.read_again;
    }
    const chunk = s.chunks[state.chunk];
    const tail = s.text[chunk.start + state.chunk_offset .. chunk.start + chunk.len];
    const limit = @min(tail.len, @as(usize, @intCast(cap)));
    const n = if (state.faults()) 1 + state.random().uintLessThan(usize, limit) else limit;
    // The reference reads the same slice of the scripted PTY, uninterrupted.
    sim_reference_feed(tail.ptr, @intCast(n));
    @memcpy(bytes[0..n], tail[0..n]);
    sim_feed(bytes, @intCast(n));
    for (state.peers[0..s.peer_count]) |*p| {
        if (p.mode == .screen and !p.closed) p.stream(tail[0..n], fifo_bytes, keeper.cutRepaint(true, p.repaint_update), keeper.cut_repaint.len, state.now + keeper.repaint_ms);
    }
    const consumed = chunk.start + state.chunk_offset + n;
    while (state.queries_seen < s.query_count and s.query_ends[state.queries_seen] <= consumed) {
        state.reply_due += sched.da_reply.len;
        state.queries_seen += 1;
    }
    state.notices();
    state.chunk_offset += n;
    if (state.chunk_offset == chunk.len) {
        state.chunk += 1;
        state.chunk_offset = 0;
        state.read_at = 0;
    } else state.read_at = state.now + if (state.faults()) jitter(5) else 0;
    return @intCast(n);
}

export fn accept_viewer() c_int {
    const id = state.accepting;
    const p = &state.peers[id];
    var live: usize = 0;
    for (state.peers[0..state.scenario.peer_count]) |*q| {
        if (q.accepted and !q.closed and !q.rejected) live += 1;
    }
    p.accepted = true;
    if (live >= viewer_slots) p.rejected = true;
    return @intCast(fd_base + id);
}

export fn verified_host(fd: c_int) c_int {
    const p = peer(fd);
    return @intFromBool(p.accepted and !p.closed and p.verified);
}

export fn verified_terminal_peer(fd: c_int) c_int {
    return verified_host(fd);
}

export fn monotonic_ms() i64 {
    return state.now;
}

// A watch that asks for more than reading has its peer checked by a child process (peer.c). No
// scenario opens one, so no child starts and none is left to reap.
export fn host_watch_start(_: c_int, _: *c_int) c_int {
    unreachable;
}
export fn host_admission_start(fd: c_int) c_int {
    peer(fd).mode = .verifying;
    return @intCast(answer_base + index(fd));
}
export fn host_check_answer(answer: c_int) c_int {
    const p = &state.peers[@intCast(answer - answer_base)];
    std.debug.assert(p.mode == .verifying);
    p.mode = .connecting;
    p.rejected = !p.verified;
    return @intFromBool(p.verified);
}
export fn host_watch_end(_: c_int, _: c_int) void {
    unreachable;
}
export fn host_watch_reap() c_int {
    return 0;
}

const Event = union(enum) { poll: usize, accept: usize, drain: usize, timeout };
const Choice = struct {
    at: i64 = never,
    event: Event = .timeout,
    ties: u32 = 0,

    fn offer(c: *Choice, at: i64, event: Event) void {
        if (at == never) return;
        const time = @max(at, state.now);
        if (time < c.at) {
            c.* = .{ .at = time, .event = event, .ties = 1 };
        } else if (time == c.at) {
            c.ties += 1;
            if (state.random().uintLessThan(u32, c.ties) == 0) c.event = event;
        }
    }
};

export fn poll_ready(fds: [*]const c_int, count: c_int, mask: c_uint, timeout: c_int) c_int {
    const deadline = if (timeout < 0) never else state.now + timeout;
    const s = &state.scenario;
    repaints();
    while (true) {
        state.steps += 1;
        if (state.steps > 200_000 or state.now > sched.final_opens + 2000) state.fail(error.NoProgress);
        if (state.failure != null) return -1;
        var choice: Choice = .{};
        choice.offer(deadline, .timeout);
        for (state.peers[0..s.peer_count], 0..) |*p, id| {
            if (p.accepted and !p.closed) choice.offer(p.read_by, .{ .drain = id });
        }
        for (fds[0..@intCast(count)], 0..) |fd, i| {
            const writable = mask & (@as(u32, 1) << @intCast(i)) != 0;
            switch (fd) {
                -1 => {},
                1 => for (state.peers[0..s.peer_count], 0..) |*p, id| {
                    if (!p.accepted) choice.offer(p.opens, .{ .accept = id });
                },
                2 => if (writable) {
                    choice.offer(state.pty_write_at, .{ .poll = i });
                } else if (state.chunk < s.chunk_count) {
                    choice.offer(@max(state.read_at, s.chunks[state.chunk].at), .{ .poll = i });
                } else {
                    // The shell exits after the final keyboard turn.
                    choice.offer(sched.final_opens + 150, .{ .poll = i });
                },
                answer_base...answer_base + sched.max_peers - 1 => choice.offer(state.now, .{ .poll = i }),
                else => {
                    const p = peer(fd);
                    choice.offer(p.closes, .{ .poll = i });
                    if (writable) {
                        const cap: usize = if (p.slow and state.faults()) 19 else p.cap;
                        if (p.filled < cap) choice.offer(p.write_at, .{ .poll = i });
                    } else if (p.next < p.count) {
                        choice.offer(@max(p.read_at, p.actions[p.next].at), .{ .poll = i });
                    }
                },
            }
        }
        if (choice.at == never) {
            state.fail(error.NoReadyEvent);
            return -1;
        }
        state.now = choice.at;
        state.selected = null;
        trace("event {any}", .{choice.event});
        switch (choice.event) {
            .timeout => return -2,
            .accept => |id| {
                state.accepting = id;
                return 0;
            },
            .poll => |i| {
                if (fds[i] >= fd_base and fds[i] < answer_base) state.selected = index(fds[i]);
                return @intCast(i);
            },
            .drain => |id| {
                const p = &state.peers[id];
                const n = if (state.faults()) 1 + state.random().uintLessThan(usize, p.filled) else p.filled;
                drain(p, n);
            },
        }
    }
}

const Observer = struct {
    /// The keeper unwinds on an error and its defer closes every viewer, so record the error first: otherwise
    /// the first close would be reported as a dropped viewer.
    pub fn check(viewers: []const keeper.Viewer, controller: ?usize) !void {
        if (state.failure) |err| return err;
        verify(viewers, controller) catch |err| {
            state.fail(err);
            return err;
        };
    }

    fn verify(viewers: []const keeper.Viewer, controller: ?usize) !void {
        if (state.input.len != 0 and !state.input_held) return error.InputLost;
        var seen: [sched.max_peers]bool = @splat(false);
        for (viewers) |v| {
            if (v.begin > v.end or v.end > v.output.len or v.used < 0 or v.used >= 4 or
                v.received > v.length or v.length > v.output.len) return error.BufferBounds;
            if (v.fd < 0) continue;
            const id = index(v.fd);
            const p = &state.peers[id];
            if (seen[id] or p.closed or !p.accepted or p.should_close or p.rejected) return error.SocketLifetime;
            seen[id] = true;
            if (!std.mem.eql(u8, @tagName(v.mode), @tagName(p.mode))) return error.ViewerMode;
            if (p.noticed != v.noticed) return error.ChangeNotification;
            if (p.received + p.filled > p.end or
                !std.mem.eql(u8, p.pipe[0..p.filled], p.expected[p.received..][0..p.filled]))
            {
                traceDiff(id, p.pipe[0..p.filled], p.expected[p.received..p.end]);
                return error.SocketByteOrder;
            }
            if (!std.mem.eql(u8, v.output[v.begin..v.end], p.expected[p.received + p.filled .. p.end])) {
                traceDiff(id, v.output[v.begin..v.end], p.expected[p.received + p.filled .. p.end]);
                return error.ReplayOrLiveFIFO;
            }
        }
        for (state.peers[0..state.scenario.peer_count], seen[0..state.scenario.peer_count]) |*p, live| {
            if (live != (p.accepted and !p.closed)) return error.SocketLifetime;
        }
        const owner = if (controller) |i| blk: {
            if (i >= viewers.len or viewers[i].fd < 0) return error.DetachedController;
            break :blk index(viewers[i].fd);
        } else null;
        if (owner != state.owner) return error.ControllerMismatch;
    }
};

export fn sim_seed(seed: u64) c_int {
    state = .{ .prng = std.Random.DefaultPrng.init(seed) };
    tracing = std.c.getenv("SIM_TRACE") != null;
    sched.arrange(&state.scenario, &state.peers, state.random());
    if (!history.reserve()) {
        state.fail(error.HistoryReserve);
        return 1;
    }
    sim_grid_init();
    defer sim_grid_free();
    const launch: keeper.Launch = switch (state.scenario.launch) {
        .managed_shell => .managed_shell,
        .sized_shell => .sized_shell,
    };
    keeper.runObserved(launch, Observer) catch |err| state.fail(err);
    const last = state.scenario.peer_count - 1;
    if (!state.eof or state.turns[last] != 1 or state.owner != null or state.reply_due != 0)
        state.fail(error.FinalGrantOrLiveness);
    for (state.peers[0..state.scenario.peer_count]) |*p| {
        if (!p.accepted or !p.closed) state.fail(error.FinalSocketLifetime);
    }
    return @intFromBool(state.failure != null);
}

// The driver prints these after a failing seed.
export fn sim_failure_name() [*:0]const u8 {
    return if (state.failure) |err| @errorName(err).ptr else "none";
}

export fn sim_failure_step() u32 {
    return state.fail_step;
}

export fn sim_failure_ms() i64 {
    return state.fail_ms;
}

// The simulated session has an established PTY, no resume inbox and memory-only history.
export fn nonblocking_master() c_int {
    return 1;
}
export fn listener_fd() c_int {
    return 1;
}
export fn pty_fd() c_int {
    return 2;
}
export fn resume_inbox() c_int {
    return -1;
}
export fn resume_timeout(delay: c_int) c_int {
    return delay;
}
export fn resume_token_env() ?[*:0]const u8 {
    return null;
}
export fn resume_now() i64 {
    return 0;
}
export fn child_pid() c_int {
    return 0;
}
export fn resume_record(_: c_int, _: c_int, _: c_int, _: i64, _: [*]const u8, _: c_int) void {
    unreachable;
}
export fn send_key(_: u8) c_int {
    unreachable;
}
export fn resume_receive(_: [*]u8, _: c_int) c_int {
    unreachable;
}
export fn history_try_write(_: **const io.HistorySlots) c_int {
    unreachable;
}
export fn history_unlock() void {
    unreachable;
}
export fn history_pid() c_int {
    unreachable;
}
export fn history_reserve(_: c_uint, _: u64) bool {
    unreachable;
}
export fn history_append(_: c_uint, _: [*]const u8, _: usize) bool {
    unreachable;
}
// No work memory: the ring of a scenario stays plain and never calls the packer.
export fn history_pack_reserve(_: usize) ?[*]u8 {
    return null;
}
export fn history_pack(_: [*]u8, _: usize, _: [*]const u8, _: usize) usize {
    unreachable;
}
export fn history_unpack(_: [*]u8, _: usize, _: [*]const u8, _: usize) bool {
    unreachable;
}
export fn history_release(_: [*]u8, _: usize) void {
    unreachable;
}
export fn history_reuse(_: [*]u8, _: usize) void {
    unreachable;
}
// The simulated terminal's page memory is not the keeper's to give back: a visit finds nothing.
export fn blank_pages_step(_: bool, _: ?*anyopaque) bool {
    return false;
}
