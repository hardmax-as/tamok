// Test doubles for the C functions the keeper's frame path calls, linked instead of io.c.
// read_frame stays the production reader (frame_io.c). Every effect a frame can have on the
// session is counted here, so a test can compare the session before and after a frame.
const std = @import("std");

pub const Effects = struct {
    pty_writes: usize = 0,
    pty_bytes: usize = 0,
    texts: usize = 0,
    displays: usize = 0,
    keys: usize = 0,
    resizes: usize = 0,
    cols: c_int = 80,
    rows: c_int = 24,
};

pub var effects: Effects = .{};
/// What verified_host answers for every viewer in the current case.
pub var verified: c_int = 0;
/// The child that checks the peer of a watch in the current case: none starts, it answers what
/// verified_host would, it ends without an answer, or it never answers.
pub var child: enum { none, answers, silent, stalled } = .none;
pub var children: struct { started: usize = 0, ended: usize = 0 } = .{};
/// Capability lines that offered a watcher more than reading.
pub var managed_offers: usize = 0;

var history_bytes: [1 << 16]u8 = undefined;

export fn reserve_history(
    capacity: *usize,
    receive: *const fn (?[*]const u8, usize, bool) callconv(.c) bool,
    replace_tail: *const fn (usize) callconv(.c) void,
) ?[*]u8 {
    _ = receive;
    _ = replace_tail;
    capacity.* = history_bytes.len;
    return &history_bytes;
}

// No work memory: the ring in these tests stays plain and never calls the packer.
export fn history_pack_reserve(block: usize) ?[*]u8 {
    _ = block;
    return null;
}

export fn history_pack(out: [*]u8, room: usize, plain: [*]const u8, n: usize) usize {
    _ = out;
    _ = room;
    _ = plain;
    _ = n;
    return 0;
}

export fn history_unpack(plain: [*]u8, n: usize, source: [*]const u8, size: usize) bool {
    _ = plain;
    _ = n;
    _ = source;
    _ = size;
    return false;
}

export fn history_release(memory: [*]u8, n: usize) void {
    _ = memory;
    _ = n;
}

export fn history_reuse(memory: [*]u8, n: usize) void {
    _ = memory;
    _ = n;
}

export fn blank_pages_step(begin: bool, step: ?*anyopaque) bool {
    _ = begin;
    _ = step;
    return false;
}

export fn stream_history_row(
    write_chunk: *const fn (*anyopaque, [*]const u8, usize) callconv(.c) bool,
    context: *anyopaque,
) bool {
    _ = write_chunk;
    _ = context;
    return false;
}

// History spills to disk only in a running session; these tests never start one.
export fn history_pid() c_int {
    return 0;
}

export fn history_reserve(slot: c_uint, sequence: u64) bool {
    _ = slot;
    _ = sequence;
    return false;
}

export fn history_append(slot: c_uint, bytes: [*]const u8, count: usize) bool {
    _ = slot;
    _ = bytes;
    _ = count;
    return false;
}

export fn history_try_write(slots: *anyopaque) c_int {
    _ = slots;
    return 0;
}

export fn history_unlock() void {}

export fn capture_history_screen(buf: [*]u8, cap: c_int, columns: *u8) c_int {
    _ = buf;
    _ = cap;
    _ = columns;
    return -2; // No screen: an empty archive answers with its header only.
}

export fn monotonic_ms() i64 {
    return 1000;
}

export fn send_bytes(fd: c_int, buf: [*]const u8, size: c_int) c_int {
    _ = fd;
    if (size >= 0 and std.mem.startsWith(u8, buf[0..@intCast(size)], "managed-")) managed_offers += 1;
    return @intFromBool(size >= 0);
}

export fn write_viewer(fd: c_int, buf: [*]const u8, size: c_int) c_int {
    _ = fd;
    _ = buf;
    return size;
}

export fn capture_snapshot(buf: [*]u8, cap: c_int) c_int {
    const snapshot = "\x1b[H\x1b[2Jsnapshot";
    if (cap < snapshot.len) return -1;
    @memcpy(buf[0..snapshot.len], snapshot);
    return snapshot.len;
}

export fn capture_active_grid(buf: [*]u8, cap: c_int, cols: *u8, rows: *u8) c_int {
    const grid = "grid";
    if (cap < grid.len) return -1;
    cols.* = @intCast(@min(effects.cols, 255));
    rows.* = @intCast(@min(effects.rows, 255));
    @memcpy(buf[0..grid.len], grid);
    return grid.len;
}

export fn send_preview(fd: c_int, buf: [*]const u8, len: c_int, room: c_int) c_int {
    _ = fd;
    _ = buf;
    _ = room;
    return @intFromBool(len >= 0);
}

export fn verified_host(fd: c_int) c_int {
    _ = fd;
    return verified;
}

export fn verified_terminal_peer(fd: c_int) c_int {
    return verified_host(fd);
}

// Frame tests begin after admission. The event-loop simulator supplies the admission double.
export fn host_admission_start(_: c_int) c_int {
    unreachable;
}

export fn host_watch_start(fd: c_int, pid: *c_int) c_int {
    if (child == .none) return -1;
    children.started += 1;
    pid.* = 1;
    return fd;
}

pub export fn host_check_answer(answer: c_int) c_int {
    _ = answer;
    return switch (child) {
        .answers => verified,
        .none, .silent => -1,
        .stalled => -2,
    };
}

export fn host_watch_reap() c_int {
    return 0;
}

export fn host_watch_end(answer: c_int, pid: c_int) void {
    _ = answer;
    _ = pid;
    children.ended += 1;
}

export fn verify_peer() c_int {
    return 0;
}

// Same bounds as io.c.
export fn resize_grid(cols: c_int, rows: c_int) c_int {
    if (cols < 1 or rows < 1 or cols > 160 or rows > 64) return 0;
    effects.resizes += 1;
    effects.cols = cols;
    effects.rows = rows;
    return 1;
}

export fn resize_grid_ext(cols: c_int, rows: c_int) c_int {
    if (cols < 1 or rows < 1 or cols > 500 or rows > 200) return 0;
    effects.resizes += 1;
    effects.cols = cols;
    effects.rows = rows;
    return 1;
}

export fn send_key(key: u8) c_int {
    _ = key;
    effects.keys += 1;
    return 1;
}

export fn write_pty(bytes: [*]const u8, len: c_int) c_int {
    _ = bytes;
    effects.pty_writes += 1;
    effects.pty_bytes += @intCast(len);
    return len;
}

export fn submit_text(bytes: [*]u8, len: c_int) c_int {
    _ = bytes;
    _ = len;
    effects.texts += 1;
    return 1;
}

export fn inject_display(bytes: [*]const u8, len: c_int) void {
    _ = bytes;
    _ = len;
    effects.displays += 1;
}

export fn close_fd(fd: c_int) void {
    _ = fd; // The test owns and closes its sockets.
}
