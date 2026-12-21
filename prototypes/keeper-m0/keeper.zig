const std = @import("std");
const c = @import("io.zig");
const history = @import("history.zig");
const Rest = @import("rest.zig").Rest;
const status = @import("program_status.zig");

pub const Launch = enum {
    fixture,
    shell,
    managed_shell,
    sized_shell,

    fn parse(args: [*]const [*:0]const u8, count: c_int) ?Launch {
        if (count == 1) return .fixture;
        if (count == 3 and std.mem.eql(u8, std.mem.span(args[1]), "--managed-shell") and
            std.mem.eql(u8, std.mem.span(args[2]), "--size-control")) return .sized_shell;
        if (count == 4 and std.mem.eql(u8, std.mem.span(args[1]), "--managed-shell")) return .managed_shell;
        if (count >= 6 and count <= 69 and std.mem.eql(u8, std.mem.span(args[1]), "--managed-shell") and
            std.mem.eql(u8, std.mem.span(args[4]), "--")) return .managed_shell;
        if (count != 2) return null;
        const option = std.mem.span(args[1]);
        if (std.mem.eql(u8, option, "--shell")) return .shell;
        if (std.mem.eql(u8, option, "--managed-shell")) return .managed_shell;
        return null;
    }
};

pub const OutputBuffer = [65536]u8;
// `rosta detach` released this controller on purpose. A terminal attach stream ends with this OSC, which terminals
// ignore, so a client that reattaches a dropped viewer (Tamok Workspace) knows to stay detached.
pub const released_trailer = "\x1b]7502;released\x07";
// Bound each background scrollback chunk so a 64 KiB viewer FIFO keeps >= 48 KiB headroom for live PTY bytes.
const scrollback_chunk_cap: usize = 16384;
const scrollback_max_rows: usize = 128;

// Watches, a keyboard grant, a size grant, a phone change watch and one-shot reads share these.
const viewer_count = 6;

// A repaint is drawn when the sizes have been still for this long. A terminal being dragged is another size again
// before the bytes arrive, and the program's own redraw for the new size has mostly passed by then.
pub const repaint_ms = 100;
// Ends a repaint that is cut short: CAN for a sequence left open, the width mode the repaint had saved, and the
// synchronized update when the repaint began one.
pub const cut_repaint = "\x18\x1b[?2027r\x1b[?2026l";
pub const begin_update = "\x1b[?2026h";
pub const end_update = "\x1b[?2026l";

pub fn cutRepaint(begun: bool, update: bool) []const u8 {
    if (!begun) return "";
    return if (update) cut_repaint else cut_repaint[0 .. cut_repaint.len - end_update.len];
}

pub const Viewer = struct {
    fd: c_int = -1,
    mode: enum { connecting, history_high, history_low, wide_attach, wide_resize, screen, status, input, raw_input, display_print, keyboard, size, watch, verifying } = .connecting,
    frame: [4]u8 = undefined,
    used: c_int = 0,

    // A notifying viewer gets one U frame when the grid changes after its last S reply.
    // The next S clears it, so a flood costs one notice per snapshot the viewer asks for.
    notify: bool = false,
    noticed: bool = false,

    // While verifying, poll only the private answer descriptor, never the peer's commands.
    check: struct {
        answer: c_int,
        deadline: i64,
        purpose: union(enum) { admission, watch: struct { child: c_int, request: u8 } },
    } = undefined,

    // Keep a complete command in the socket viewer until the grant holder finishes its payload.
    // Command and keyboard payloads reuse the output buffer while this viewer cannot stream.
    cursor_high: u32 = 0,
    length: usize = 0,
    received: usize = 0,

    // One owned FIFO for both the frozen VT snapshot and subsequent PTY
    // chunks. No grid references or pointers into the reusable PTY buffer.
    output: *OutputBuffer,
    begin: usize = 0,
    end: usize = 0,

    // Progressive attach (TAM-252): emits visible-screen ('V') + ready ('Y'), then framed live
    // PTY output ('O') with top priority and newest-first scrollback chunks ('B' ... 'E').
    progressive: bool = false,
    scrollback_cursor: u64 = 0,
    scrollback_seq: u32 = 0,
    scrollback_sent: u64 = 0,
    scrollback_done: bool = true,
    injected_len: usize = 0,
    detach_controller: bool = false,
    // The controller's keystroke the PTY had no room for: a child busy redrawing reads no input. The keeper
    // stops reading this viewer until the PTY takes the byte, so input stays in order in the bounded socket
    // buffer instead of the controller being dropped.
    pending_key: ?u8 = null,
    // `rosta detach` released this screen viewer: it only drains the trailer, until `release_deadline`.
    releasing: bool = false,
    release_deadline: i64 = 0,
    // The viewer's terminal or the grid changed size, so output drawn for one width may have reached the other:
    // wrapped at the wrong column, cut, or reflowed differently. The grid is drawn again at this time, once the
    // viewer has the bytes queued before it.
    repaint_at: ?i64 = null,
    // The end of a repaint in the queue. Until it is sent, the program's output may take its place.
    repaint_end: usize = 0,
    // Whether its first bytes have left, and whether output has taken the place of the rest since a whole one was sent.
    repaint_begun: bool = false,
    repaint_update: bool = false,
    repaint_cut: bool = false,
    // The terminal is as wide as the grid: its own size, below the limit where a client sends the limit instead.
    same_width: bool = false,

    fn flush(v: *Viewer) bool {
        const bytes = v.output[v.begin..v.end];
        const n = c.write_viewer(v.fd, bytes.ptr, @intCast(bytes.len));
        if (n < 0) return false;
        if (n > 0 and v.repaint_end != 0) v.repaint_begun = true;
        v.begin += @intCast(n);
        if (v.begin == v.end) {
            v.begin = 0;
            v.end = 0;
            v.repaint_end = 0;
        }
        return true;
    }

    // `rosta detach` released this controller. Its unsent output no longer matters: the trailer replaces it, and
    // the viewer then only drains, so a backed-up socket still gets the trailer before the close.
    fn release(v: *Viewer, slot: usize, controller: *?usize) void {
        if (controller.* == slot) controller.* = null;
        const now = milliseconds() orelse return v.detach(slot, controller);
        if (!v.live() or v.progressive) return v.detach(slot, controller);
        @memcpy(v.output[0..released_trailer.len], released_trailer);
        v.begin = 0;
        v.end = released_trailer.len;
        v.repaint_end = 0;
        v.releasing = true;
        v.release_deadline = now + release_ms;
        if (!v.flush() or v.end == 0) v.detach(slot, controller);
    }

    /// Streams the session's output. Between the two halves of a wide resize it still does.
    fn live(v: *const Viewer) bool {
        return v.mode == .screen or v.mode == .wide_resize;
    }

    // A progressive stream is framed for a client that reads it as a log (`rosta tail`) and gets no repaint.
    fn oweRepaint(v: *Viewer) void {
        if (v.progressive) return;
        v.repaint_at = (milliseconds() orelse 0) + repaint_ms;
    }

    fn sendRepaint(v: *Viewer) bool {
        std.debug.assert(v.live() and !v.progressive and v.end == 0);
        const n = c.capture_repaint(v.output, v.output.len, v.same_width);
        if (n == c.repaint_later) return true;
        v.repaint_at = null;
        // A screen too dense for the queue cannot be attached to either. Half of a repaint must not be the last word.
        if (n < 0) return !v.repaint_cut;
        v.repaint_cut = false;
        v.repaint_begun = false;
        v.end = @intCast(n);
        v.repaint_update = std.mem.startsWith(u8, v.output[0..v.end], begin_update);
        v.repaint_end = v.end;
        return v.flush();
    }

    /// Makes room for the program's output, which must not cost the viewer its connection. The next repaint draws
    /// over what the output then does to the half-drawn screen.
    fn dropRepaint(v: *Viewer) void {
        const rest = v.end - v.repaint_end;
        const cut = cutRepaint(v.repaint_begun, v.repaint_update);
        std.mem.copyForwards(u8, v.output[cut.len..][0..rest], v.output[v.repaint_end..v.end]);
        @memcpy(v.output[0..cut.len], cut);
        if (v.repaint_begun) v.repaint_cut = true;
        v.begin = 0;
        v.end = cut.len + rest;
        v.repaint_end = 0;
        v.oweRepaint();
    }

    fn sendSnapshot(v: *Viewer) bool {
        const n = c.capture_snapshot(v.output, v.output.len);
        if (n < 0) return false;
        v.end = @intCast(n);
        return v.flush();
    }

    fn appendOutput(v: *Viewer, bytes: []const u8) bool {
        var tail = bytes;
        if (v.end == 0) {
            const n = c.write_viewer(v.fd, bytes.ptr, @intCast(bytes.len));
            if (n < 0) return false;
            tail = bytes[@intCast(n)..];
        }
        if (tail.len > v.output.len - (v.end - v.begin) and v.repaint_end > v.begin + cut_repaint.len) v.dropRepaint();
        const pending = v.end - v.begin;
        if (tail.len > v.output.len - pending) return false;
        if (tail.len > v.output.len - v.end) {
            std.mem.copyForwards(u8, v.output[0..pending], v.output[v.begin..v.end]);
            v.repaint_end -|= v.begin;
            v.begin = 0;
            v.end = pending;
        }
        @memcpy(v.output[v.end..][0..tail.len], tail);
        v.end += tail.len;
        return true;
    }

    fn appendFramedOutput(v: *Viewer, bytes: []const u8) bool {
        if (bytes.len == 0) return true;
        var hdr = [8]u8{ 1, 'O', 0, 0, 0, 0, 0, 0 };
        std.mem.writeInt(u32, hdr[4..8], @intCast(bytes.len), .big);
        const pending = v.end - v.begin;
        if (hdr.len + bytes.len > v.output.len - pending) return false;
        return v.appendOutput(&hdr) and v.appendOutput(bytes);
    }

    fn beginProgressive(v: *Viewer, granted: bool) bool {
        v.mode = .screen;
        v.progressive = true;
        var cols: u8 = undefined;
        var rows: u8 = undefined;
        // Reserve room for 'V' header (8) + 'Y' ready frame (20) + optional immediate 'E' frame (12).
        const max_grid = v.output.len - 40;
        const n = c.capture_active_grid(v.output[8..].ptr, @intCast(max_grid), &cols, &rows);
        if (n < 0) return false;
        const grid_len: usize = @intCast(n);
        v.output[0..4].* = .{ 1, 'V', cols, rows };
        std.mem.writeInt(u32, v.output[4..8], @intCast(grid_len), .big);

        const wm = history.watermark();
        const ready_off = 8 + grid_len;
        v.output[ready_off..][0..4].* = .{ 1, 'Y', @intFromBool(granted), 0 };
        std.mem.writeInt(u64, v.output[ready_off + 4 ..][0..8], wm.anchor, .big);
        std.mem.writeInt(u64, v.output[ready_off + 12 ..][0..8], wm.available, .big);
        v.end = ready_off + 20;

        v.scrollback_seq = 0;
        v.scrollback_sent = 0;
        if (wm.available == 0) {
            v.scrollback_cursor = 0;
            v.scrollback_done = true;
            writeScrollbackComplete(v.output[v.end..][0..12], false, 0);
            v.end += 12;
        } else {
            v.scrollback_cursor = wm.anchor;
            v.scrollback_done = false;
        }
        return v.flush();
    }

    fn pumpScrollback(v: *Viewer) bool {
        std.debug.assert(v.mode == .screen and v.progressive and !v.scrollback_done and v.end == 0);
        const found = history.scrollbackChunk(v.scrollback_cursor, v.output[20 .. 20 + scrollback_chunk_cap], scrollback_max_rows);
        if (found) |page| {
            if (page.count > 0) {
                v.output[0..4].* = .{ 1, 'B', 0, 0 };
                std.mem.writeInt(u64, v.output[4..12], page.older, .big);
                std.mem.writeInt(u32, v.output[12..16], v.scrollback_seq, .big);
                std.mem.writeInt(u32, v.output[16..20], @intCast(page.count), .big);
                v.scrollback_seq +%= 1;
                v.scrollback_sent += page.count;
                v.scrollback_cursor = page.older;
                v.end = 20 + page.count;
                if (page.older == 0) {
                    v.scrollback_done = true;
                    writeScrollbackComplete(v.output[v.end..][0..12], false, v.scrollback_sent);
                    v.end += 12;
                }
                return v.flush();
            }
        }
        v.scrollback_done = true;
        writeScrollbackComplete(v.output[0..12], found == null, v.scrollback_sent);
        v.end = 12;
        return v.flush();
    }

    fn writeScrollbackComplete(dst: *[12]u8, truncated: bool, total_bytes: u64) void {
        dst[0..4].* = .{ 1, 'E', @intFromBool(truncated), 0 };
        std.mem.writeInt(u64, dst[4..12], total_bytes, .big);
    }

    fn receiveInput(v: *Viewer) bool {
        const n = c.read_payload(v.fd, v.output[v.received..].ptr, @intCast(v.length - v.received));
        if (n <= 0) return false;
        v.received += @intCast(n);
        if (v.received < v.length) return true;
        if (v.mode == .keyboard) {
            const len: c_int = @intCast(v.length);
            v.length = 0;
            v.received = 0;
            // One nonblocking PTY write. A short write closes the grant without retry.
            return c.write_pty(v.output, len) == len;
        }
        if (v.mode == .raw_input) {
            const len: c_int = @intCast(v.length);
            const written = c.write_pty(v.output, len);
            const ack = [4]u8{ 1, if (written == len) 'T' else if (written <= 0) 'F' else 'U', 0, 0 };
            _ = c.send_bytes(v.fd, &ack, ack.len);
            return false;
        }
        if (v.mode == .display_print) {
            const len: c_int = @intCast(v.length);
            c.inject_display(v.output, len);
            v.injected_len = v.length;
            const ack = [4]u8{ 1, 'T', 0, 0 };
            _ = c.send_bytes(v.fd, &ack, ack.len);
            return false;
        }
        const result = c.submit_text(v.output, @intCast(v.length));
        const ack = [4]u8{ 1, if (result == 1) 'T' else if (result == 0) 'F' else 'U', 0, 0 };
        _ = c.send_bytes(v.fd, &ack, ack.len);
        return false;
    }

    pub fn command(v: *Viewer, slot: usize, controller: *?usize, record: *const status.Records, launch: Launch, size_busy: bool) bool {
        if (v.length != 0) return v.receiveInput();
        v.used = c.read_frame(v.fd, &v.frame, v.used);
        if (v.used < 0) return false;
        if (v.used < 4) return true;
        v.used = 0;
        const frame = v.frame;
        if (v.mode == .history_high) {
            v.cursor_high = std.mem.readInt(u32, &v.frame, .big);
            v.mode = .history_low;
            return true;
        }
        if (v.mode == .history_low) {
            const cursor = (@as(u64, v.cursor_high) << 32) | std.mem.readInt(u32, &v.frame, .big);
            if (history.packet(cursor, v.output)) |n| _ = c.send_preview(v.fd, v.output, @intCast(n), 0);
            return false;
        }
        if (v.mode == .wide_attach) {
            const cols = std.mem.readInt(u16, frame[0..2], .big);
            const rows = std.mem.readInt(u16, frame[2..4], .big);
            if (c.resize_grid_ext(cols, rows) == 0) return false;
            controller.* = slot;
            v.mode = .screen;
            v.same_width = cols < 500;
            var cap_cols: u8 = undefined;
            var cap_rows: u8 = undefined;
            const n = c.capture_active_grid(v.output[4..].ptr, v.output.len - 4, &cap_cols, &cap_rows);
            if (n < 0) return false;
            v.output[0..4].* = .{ 1, 'G', 0, 0 };
            v.end = 4 + @as(usize, @intCast(n));
            return v.flush();
        }
        if (v.mode == .wide_resize) {
            const cols = std.mem.readInt(u16, frame[0..2], .big);
            const rows = std.mem.readInt(u16, frame[2..4], .big);
            v.mode = .screen;
            if (controller.* == slot) {
                v.same_width = c.resize_grid_ext(cols, rows) != 0 and cols < 500;
                v.oweRepaint();
            }
            return true;
        }
        if (frame[0] != 1) return false;
        switch (v.mode) {
            .connecting => switch (frame[1]) {
                'H' => {
                    if (frame[2] != 0 or frame[3] != 0) return false;
                    v.mode = .history_high;
                    return true;
                },
                // Terminal attach claims input and geometry in a single event-loop turn.
                'L' => {
                    if (launch == .fixture) return false;
                    if (launch != .shell and c.verified_terminal_peer(v.fd) == 0) return false;
                    if (controller.* != null or size_busy) {
                        _ = c.send_bytes(v.fd, &.{ 1, 'B', 0, 0 }, 4);
                        return false;
                    }
                    if (c.resize_grid(frame[2], frame[3]) == 0) return false;
                    controller.* = slot;
                    v.mode = .screen;
                    v.same_width = frame[2] < 160;
                    // Queue the receipt and active grid together. Retained rows belong to H.
                    var cols: u8 = undefined;
                    var rows: u8 = undefined;
                    const n = c.capture_active_grid(v.output[4..].ptr, v.output.len - 4, &cols, &rows);
                    if (n < 0) return false;
                    v.output[0..4].* = .{ 1, 'G', 0, 0 };
                    v.end = 4 + @as(usize, @intCast(n));
                    return v.flush();
                },
                // Wide terminal attach (u16 cols <= 500, rows <= 200): followed by 4-byte [cols_be, rows_be].
                'N' => {
                    if (launch == .fixture or frame[2] != 0 or frame[3] != 0) return false;
                    if (launch != .shell and c.verified_terminal_peer(v.fd) == 0) return false;
                    if (controller.* != null or size_busy) {
                        _ = c.send_bytes(v.fd, &.{ 1, 'B', 0, 0 }, 4);
                        return false;
                    }
                    v.mode = .wide_attach;
                    return true;
                },
                // Progressive attach (TAM-252): immediate visible-screen ('V') + ready ('Y'),
                // then unblocked live PTY frames ('O') and newest-first background scrollback ('B'...'E').
                // Zero dimensions attach read-only; non-zero dimensions claim control and resize like 'L'.
                'F' => {
                    if (launch == .fixture) return false;
                    const want_control = frame[2] != 0 or frame[3] != 0;
                    if (want_control) {
                        if (frame[2] == 0 or frame[3] == 0) return false;
                        if (launch != .shell and c.verified_terminal_peer(v.fd) == 0) return false;
                        if (controller.* != null or size_busy) {
                            _ = c.send_bytes(v.fd, &.{ 1, 'B', 0, 0 }, 4);
                            return false;
                        }
                        if (c.resize_grid(frame[2], frame[3]) == 0) return false;
                        controller.* = slot;
                    } else if (launch == .sized_shell) {
                        return false;
                    }
                    return v.beginProgressive(want_control);
                },
                'A' => {
                    if (launch == .sized_shell) return false;
                    v.mode = .screen;
                    return v.sendSnapshot();
                },
                'P' => {
                    if (frame[2] != 0 or frame[3] != 0) return false;
                    const now = milliseconds() orelse return false;
                    var reply = [8]u8{ 1, 'P', 0, 0, 0, 0, 0, 0 };
                    if (now >= record.prompt_at and now - record.prompt_at < 15_000) {
                        reply[2] = record.prompt_agent;
                        std.mem.writeInt(u32, reply[4..8], record.prompt_revision, .big);
                    }
                    _ = c.send_bytes(v.fd, &reply, reply.len);
                    return false;
                },
                'D' => {
                    if (frame[3] != 0) return false;
                    var row: [status.max_detail_bytes]u8 = undefined;
                    const bytes = record.detail(frame[2], &row);
                    _ = c.send_bytes(v.fd, bytes.ptr, @intCast(bytes.len));
                    return false; // One bounded lookup, then EOF.
                },
                'S' => {
                    if (frame[2] == 0 and frame[3] == 1) {
                        // A read-only change watch: a grid now, then U and S as for a keyboard grant.
                        v.mode = .watch;
                        v.notify = true;
                        return v.sendGrid();
                    }
                    if (frame[2] == 0 and frame[3] == 0) _ = sendPreview(v.fd, 0);
                    return false; // One frozen grid, then EOF. Never enter screen mode.
                },
                'Z' => {
                    if (launch != .sized_shell or frame[2] != 0 or frame[3] != 0) return false;
                    if (size_busy) {
                        _ = c.send_bytes(v.fd, &.{ 1, 'B', 0, 0 }, 4);
                        return false;
                    }
                    v.mode = .size;
                    return c.send_bytes(v.fd, &.{ 1, 'G', 0, 0 }, 4) != 0;
                },
                'J' => {
                    if ((launch != .managed_shell and launch != .sized_shell) or frame[2] != 0 or frame[3] > 1 or
                        c.verified_host(v.fd) == 0) return false;
                    if (controller.* != null) {
                        _ = c.send_bytes(v.fd, &.{ 1, 'B', 0, 0 }, 4);
                        return false;
                    }
                    controller.* = slot;
                    v.mode = .keyboard;
                    v.notify = frame[3] == 1;
                    return c.send_bytes(v.fd, &.{ 1, 'G', 0, 0 }, 4) != 0;
                },
                'C' => {
                    const length = std.mem.readInt(u16, frame[2..4], .big);
                    if ((launch != .managed_shell and launch != .sized_shell) or length == 0 or length > 1023 or
                        controller.* != null or c.verified_host(v.fd) == 0) return false;
                    controller.* = slot;
                    v.mode = .input;
                    v.length = length;
                    return c.send_bytes(v.fd, &.{ 1, 'G', 0, 0 }, 4) != 0;
                },
                // Authenticated raw one-shot PTY write (rosta send): exact bytes, no forced paste or Return.
                'R' => {
                    const length = std.mem.readInt(u16, frame[2..4], .big);
                    if (launch == .fixture or length == 0 or length > 8192) return false;
                    if (launch != .shell and c.verified_host(v.fd) == 0) return false;
                    v.mode = .raw_input;
                    v.length = length;
                    return c.send_bytes(v.fd, &.{ 1, 'G', 0, 0 }, 4) != 0;
                },
                // Authenticated display-only VT injection (rosta print): updates grid/viewers without PTY stdin.
                'M' => {
                    const length = std.mem.readInt(u16, frame[2..4], .big);
                    if (launch == .fixture or length == 0 or length > 8192) return false;
                    if (launch != .shell and c.verified_host(v.fd) == 0) return false;
                    v.mode = .display_print;
                    v.length = length;
                    return c.send_bytes(v.fd, &.{ 1, 'G', 0, 0 }, 4) != 0;
                },
                // Authenticated controller detach (rosta detach): releases active local controller cleanly.
                'X' => {
                    if (launch == .fixture or frame[2] != 0 or frame[3] != 0) return false;
                    if (launch != .shell and c.verified_host(v.fd) == 0) return false;
                    v.detach_controller = true;
                    _ = c.send_bytes(v.fd, &.{ 1, 'T', 0, 0 }, 4);
                    return false;
                },
                'W' => {
                    // A capability line only tells the watcher what to offer. J, C, G and L check the
                    // peer again before any grant, so a child process answers for a watch. The
                    // keeper never runs that check itself: without a child, or without a clock for
                    // its deadline, the watcher is offered a read-only session.
                    const asks_host = launch == .managed_shell and frame[2] == 1 and (frame[3] == 1 or frame[3] == 3 or frame[3] == 4);
                    if (asks_host) {
                        if (milliseconds()) |now| {
                            var child: c_int = undefined;
                            const answer = c.host_watch_start(v.fd, &child);
                            if (answer >= 0) {
                                v.check = .{ .answer = answer, .deadline = now + check_ms, .purpose = .{ .watch = .{ .child = child, .request = frame[3] } } };
                                v.mode = .verifying;
                                return true;
                            }
                        }
                    }
                    return v.answerWatch(frame, launch, false, record);
                },
                else => return false,
            },
            .status => return false, // A watch connection is read-only.
            .size => {
                if (frame[1] != 'R') return false;
                const ok = c.resize_grid(frame[2], frame[3]) != 0;
                return c.send_bytes(v.fd, &.{ 1, if (ok) 'T' else 'F', 0, 0 }, 4) != 0;
            },
            .watch => return frame[1] == 'S' and frame[2] == 0 and frame[3] == 0 and v.sendGrid(),
            .keyboard => {
                if (frame[1] == 'S') return frame[2] == 0 and frame[3] == 0 and v.sendGrid();
                if (frame[1] != 'I') return false;
                const length = std.mem.readInt(u16, frame[2..4], .big);
                if (length == 0 or length > 8192) return false;
                v.length = length;
                return true;
            },
            .history_high, .history_low, .wide_attach, .wide_resize, .input, .raw_input, .display_print, .verifying => unreachable,
            .screen => {},
        }
        switch (frame[1]) {
            'G' => {
                if (launch != .fixture and controller.* != null and controller.* != slot) return false;
                if (controller.* == null) {
                    if (launch == .managed_shell and c.verified_host(v.fd) == 0) return false;
                    controller.* = slot;
                }
            },
            // The controller sends this when its own terminal changed, even if that ended at the grid's size.
            'R' => if (controller.* == slot) {
                v.same_width = c.resize_grid(frame[2], frame[3]) != 0 and frame[2] < 160;
                v.oweRepaint();
            },
            'Q' => {
                if (frame[2] != 0 or frame[3] != 0) return false;
                v.mode = .wide_resize;
            },
            'K' => if (launch == .fixture) {
                _ = c.send_key(frame[2]);
            } else return false,
            'I' => {
                if (launch == .fixture or controller.* != slot or frame[3] != 0) return false;
                const n = c.write_pty(frame[2..3].ptr, 1);
                if (n == 0) v.pending_key = frame[2];
                return n >= 0;
            },
            else => return false,
        }
        return true;
    }

    fn sendGrid(v: *Viewer) bool {
        // Output after this capture raises a new notice. Leave room behind the packet for it and
        // for one unread notice queued before the request. The kernel also charges each mbuf
        // (at least 256 bytes) against the send buffer, so a stalled reader of a small grid
        // needs more room than the eight bytes of the two notices.
        v.noticed = false;
        return sendPreview(v.fd, if (v.notify) 1024 else 0);
    }

    // Never blocks. A notice the socket cannot take closes the viewer, and for a keyboard viewer
    // its grant, without retry.
    fn notice(v: *Viewer) bool {
        if (!v.notify or v.noticed or (v.mode != .keyboard and v.mode != .watch)) return true;
        v.noticed = true;
        return c.send_bytes(v.fd, &.{ 1, 'U', 0, 0 }, 4) != 0;
    }

    fn sendStatus(v: *Viewer, record: *const status.Records) bool {
        var row: [status.max_row_bytes]u8 = undefined;
        const bytes = record.summary(&row);
        return c.send_bytes(v.fd, bytes.ptr, @intCast(bytes.len)) != 0;
    }

    // The capability line and the first status row of a watch. `host` says whether the peer of a
    // managed shell is the verified host.
    fn answerWatch(v: *Viewer, frame: [4]u8, launch: Launch, host: bool, record: *const status.Records) bool {
        if (frame[2] == 1 and (frame[3] == 3 or frame[3] == 4)) {
            // Mode 4 also offers J 0 1 and S 0 1. Mode 3 keeps its original replies.
            const notify = frame[3] == 4;
            const caps: []const u8 = if (launch == .sized_shell)
                (if (notify) "managed-keys-size-notify-v1\n" else "managed-keys-size-v1\n")
            else if (launch == .managed_shell and host)
                (if (notify) "managed-keys-notify-v1\n" else "managed-keys-v1\n")
            else if (notify and launch != .fixture)
                "screen-notify-v1\n"
            else
                "screen-v1\n";
            if (c.send_bytes(v.fd, caps.ptr, @intCast(caps.len)) == 0) return false;
        } else if (frame[2] == 1 and frame[3] == 2 and launch == .sized_shell) {
            const caps = "managed-size-v1\n";
            if (c.send_bytes(v.fd, caps.ptr, caps.len) == 0) return false;
        } else if (frame[2] == 1 and frame[3] <= 1) {
            const managed = frame[3] == 1 and (launch == .sized_shell or (launch == .managed_shell and host));
            const capabilities: []const u8 = if (managed) "managed-send-v1\n" else "screen-v1\n";
            if (c.send_bytes(v.fd, capabilities.ptr, @intCast(capabilities.len)) == 0) return false;
        }
        v.mode = .status;
        return v.sendStatus(record);
    }

    fn beginAdmission(v: *Viewer) bool {
        const now = milliseconds() orelse return false;
        const answer = c.host_admission_start(v.fd);
        if (answer < 0) return false;
        v.check = .{ .answer = answer, .deadline = now + check_ms, .purpose = .admission };
        v.mode = .verifying;
        return true;
    }

    fn endCheck(v: *Viewer) void {
        if (v.mode != .verifying) return;
        switch (v.check.purpose) {
            .admission => c.close_fd(v.check.answer),
            .watch => |watch| c.host_watch_end(v.check.answer, watch.child),
        }
        v.mode = .connecting;
    }

    pub fn finishCheck(v: *Viewer, slot: usize, controller: *?usize, record: *const status.Records, launch: Launch, answer: c_int) void {
        v.endCheck();
        switch (v.check.purpose) {
            .admission => {
                // Poll readiness can arrive at the deadline. A late success grants nothing.
                if (answer != 1 or (milliseconds() orelse v.check.deadline) >= v.check.deadline) v.detach(slot, controller);
            },
            .watch => |watch| {
                if (!v.answerWatch(.{ 1, 'W', 1, watch.request }, launch, answer == 1, record)) v.detach(slot, controller);
            },
        }
    }

    fn detach(v: *Viewer, slot: usize, controller: *?usize) void {
        v.endCheck();
        c.close_fd(v.fd);
        v.* = .{ .output = v.output };
        if (controller.* == slot) controller.* = null;
    }
};

fn sendPreview(fd: c_int, room: c_int) bool {
    var packet: [8 + 65536]u8 = undefined;
    packet[0..2].* = .{ 1, 'S' };
    const n = c.capture_active_grid(packet[8..].ptr, packet.len - 8, &packet[2], &packet[3]);
    if (n < 0) return false;
    std.mem.writeInt(u32, packet[4..8], @intCast(n), .big);
    return c.send_preview(fd, &packet, 8 + n, room) != 0;
}

fn noticeChange(viewers: []Viewer, controller: *?usize) void {
    for (viewers, 0..) |*v, i| {
        if (!v.notice()) v.detach(i, controller);
    }
}

fn publish(viewers: []Viewer, controller: *?usize, record: *const status.Records) void {
    for (viewers, 0..) |*v, i| {
        if (v.mode == .status and !v.sendStatus(record)) v.detach(i, controller);
    }
}

fn pumpAnyScrollback(viewers: []Viewer, controller: *?usize) bool {
    var pumped = false;
    for (viewers, 0..) |*v, i| {
        if (v.mode == .screen and v.progressive and !v.scrollback_done and v.end == 0) {
            if (!v.pumpScrollback()) v.detach(i, controller);
            pumped = true;
        }
    }
    return pumped;
}

// The protocol tests import this file and supply their own entry point.
comptime {
    if (@import("root") == @This() and !@import("builtin").is_test) @export(&main, .{ .name = "main" });
}

fn main(argc: c_int, argv: [*]const [*:0]const u8) callconv(.c) c_int {
    if (argc == 3 and std.mem.eql(u8, std.mem.span(argv[1]), "--read-history"))
        return history.read(std.mem.span(argv[2]));
    if (argc == 2 and std.mem.eql(u8, std.mem.span(argv[1]), "--verify-peer")) return c.verify_peer();
    const resuming = argc >= 5 and argc <= 68 and std.mem.eql(u8, std.mem.span(argv[1]), "--resume");
    const launch: Launch = if (resuming) .managed_shell else Launch.parse(argv, argc) orelse {
        const usage = "usage: rosta [--shell | --managed-shell [--size-control | SYSTEM_SHELL DIRECTORY [-- PROGRAM [ARG...]]]] (in a private session directory)\n" ++
            "       rosta --read-history KEEPER_PID (with TAMOK_KEEPER_HISTORY_ROOT)\n";
        _ = std.c.write(2, usage, usage.len);
        return 2;
    };
    const managed_cmd = launch == .managed_shell and !resuming and argc >= 6;
    const allocated = launch == .managed_shell and !resuming and (argc == 4 or managed_cmd);
    if (!history.reserve()) return 2;
    if (launch != .fixture and c.resume_open() != 0) return 1;
    if (resuming and c.resume_token_env() == null) return 1;
    const started = if (resuming) c.start_resume(argv[2], argv[3], argv + 4) else switch (launch) {
        .fixture => c.start_fixture(),
        .shell, .sized_shell => c.start_shell(),
        .managed_shell => if (managed_cmd) c.start_managed_command(argv[2], argv[3], argv + 5) else if (allocated) c.start_managed(argv[2], argv[3]) else c.start_shell(),
    };
    if (started != 0) {
        c.resume_close(0);
        return 1;
    }
    defer if (allocated) c.remove_managed_directory();
    if (launch != .fixture) history.startSpill();
    defer history.close();
    const loop = run(launch);
    const exit_status = c.finish_session();
    c.resume_close(@intFromBool(exit_status == 0));
    loop catch return 1;
    return if (launch == .fixture) 0 else exit_status;
}

fn resumeBody(body: []const u8) void {
    const env = c.resume_token_env() orelse return;
    var buffer: [8192]u8 = undefined;
    const report = @import("program_resume.zig").parse(body, std.mem.span(env)["OSC7577_TOKEN=".len..], c.resume_now(), &buffer) orelse return;
    c.resume_record(c.pty_fd(), c.child_pid(), report.pid, report.timestamp, report.data.ptr, @intCast(report.data.len));
}

fn run(launch: Launch) !void {
    return runObserved(launch, void);
}

// Tests inspect the completed event before the next poll. Production has no observer.
pub fn runObserved(launch: Launch, comptime Observer: type) !void {
    if (c.nonblocking_master() == 0) return error.PtySetup;
    var scanner: status.Scanner = .{};
    var record: status.Records = undefined;
    record.init();
    var buffers: [viewer_count]OutputBuffer = undefined;
    var viewers: [viewer_count]Viewer = undefined;
    for (&viewers, &buffers) |*v, *buffer| v.* = .{ .output = buffer };
    defer for (&viewers) |*v| {
        v.endCheck();
        if (v.fd >= 0) c.close_fd(v.fd);
    };
    var controller: ?usize = null;
    var output: [4096]u8 = undefined;
    var unread: []const u8 = "";
    var pending_reply: []const u8 = "";
    var idle = false;
    var rest = Rest{ .ms = rest_ms };
    var size = c.grid_size();
    while (true) {
        if (Observer != void) try Observer.check(&viewers, controller);
        // Hold at most one fixed reply and one PTY chunk. Resume the parser at
        // the exact next byte after the child makes room on its input queue.
        while (pending_reply.len == 0 and unread.len > 0) {
            const event = scanner.feed(unread[0]);
            unread = unread[1..];
            switch (event orelse continue) {
                .program_resume => |body| resumeBody(body),
                .reply => |bytes| pending_reply = bytes,
                .report => |body| if (record.replace(body)) {
                    if (record.prompt_agent != 0) record.prompt_at = milliseconds() orelse -15_000;
                    publish(&viewers, &controller, &record);
                },
                .prompt => if (record.endActive()) {
                    publish(&viewers, &controller, &record);
                },
                .reset => if (record.clear()) {
                    publish(&viewers, &controller, &record);
                },
            }
        }
        const resume_slot = 2 + viewer_count;
        // The PTY again, polled for room on its input queue while a held keystroke waits, so its output
        // keeps being read meanwhile: a child blocked writing output would never read its input.
        const key_slot = resume_slot + 1;
        var fds: [key_slot + 1]c_int = @splat(-1);
        fds[0..2].* = .{ c.listener_fd(), c.pty_fd() };
        fds[resume_slot] = c.resume_inbox();
        // Screen input stays in its bounded socket buffer until the complete
        // protocol reply has reached the PTY. Watch attachments can proceed.
        var write_mask: c_uint = if (pending_reply.len != 0) 1 << 1 else 0;
        // Only the controller can hold a key ('I' needs control), and it is not read meanwhile, so only a write
        // shows that it hung up. Probe it while a new connection may ask for control, so that one is not
        // refused as busy behind a dead controller.
        var holder: ?usize = if (controller) |owner| (if (viewers[owner].pending_key != null) owner else null) else null;
        if (holder) |owner| {
            const asking = for (&viewers) |*v| {
                if (v.fd >= 0 and v.mode == .connecting) break true;
            } else false;
            if (asking and c.write_viewer(viewers[owner].fd, viewers[owner].output, 0) < 0) {
                viewers[owner].detach(owner, &controller);
                holder = null;
            }
        }
        if (holder != null and pending_reply.len == 0) {
            fds[key_slot] = c.pty_fd();
            write_mask |= 1 << key_slot;
        }
        // Everything the last event asked for is done, and the PTY bytes it read are parsed.
        history.settle();
        var delay_ms = c.resume_timeout(history.flushForPoll());
        var pending_scrollback = false;
        for (&viewers, 2.., 0..) |*v, i, slot| {
            if (v.repaint_at) |at| if (v.end == 0 and !v.releasing) {
                const left = at - (milliseconds() orelse at);
                if (left > 0) {
                    if (delay_ms < 0 or left < delay_ms) delay_ms = @intCast(left);
                } else if (!v.sendRepaint()) {
                    v.detach(slot, &controller);
                    continue;
                }
            };
            if (v.mode == .verifying) {
                // Keep serving the PTY and admitted viewers until the check answers or expires.
                const left = v.check.deadline - (milliseconds() orelse v.check.deadline);
                if (left <= 0) {
                    v.finishCheck(slot, &controller, &record, launch, 0);
                    history.busy();
                    continue;
                }
                fds[i] = v.check.answer;
                if (delay_ms < 0 or left < delay_ms) delay_ms = @intCast(left);
            } else if (v.releasing) {
                const left = v.release_deadline - (milliseconds() orelse v.release_deadline);
                if (v.end == 0 or left <= 0) {
                    v.detach(slot, &controller);
                    continue;
                }
                write_mask |= @as(c_uint, 1) << @intCast(i);
                fds[i] = v.fd;
                if (delay_ms < 0 or left < delay_ms) delay_ms = @intCast(left);
            } else if (v.end != 0) {
                write_mask |= @as(c_uint, 1) << @intCast(i);
                fds[i] = v.fd;
            } else if (!waitsForPty(v, holder != null, pending_reply.len != 0)) {
                fds[i] = v.fd;
                if (v.mode == .screen and v.progressive and !v.scrollback_done) pending_scrollback = true;
            }
        }
        if (pending_scrollback) delay_ms = 0;
        // A child that was signalled at the end of its check exits a moment later.
        if (c.host_watch_reap() != 0 and (delay_ms < 0 or delay_ms > reap_ms)) delay_ms = reap_ms;
        // The last poll timed out, and the checks that reached their deadline have been answered
        // above. History is packed only now, a piece at a time, with a poll between the pieces.
        if (idle) {
            idle = false;
            if (history.quiet()) continue;
            // The terminal keeps pages it has zeroed. After a rest they go back to the system, a
            // bounded step at a time. The poll below looks for input between the steps.
            const begin = !rest.visiting;
            if (!begin or (rest.owed and rest.due(milliseconds()))) rest.stepped(c.blank_pages_step(begin, null));
        }
        const ready = c.poll_ready(&fds, fds.len, write_mask, rest.limit(delay_ms));
        if (ready == -3) continue; // A signal says nothing about quiet or input.
        if (ready == -2) {
            // Pump one bounded scrollback chunk per idle poll turn so PTY output and client input
            // always retain top priority between chunks.
            if (pending_scrollback and pumpAnyScrollback(&viewers, &controller)) {
                history.ready();
                rest.handled();
                continue;
            }
            // A pending history batch can retry while the PTY is idle.
            idle = true;
            continue;
        }
        history.ready();
        rest.handled();
        switch (ready) {
            0 => {
                const fd = c.accept_viewer();
                if (fd < 0) continue;
                for (&viewers, 0..) |*v, slot| {
                    if (v.fd < 0) {
                        v.fd = fd;
                        if (launch == .sized_shell and !v.beginAdmission()) v.detach(slot, &controller);
                        break;
                    }
                } else c.close_fd(fd);
            },
            1 => {
                if (pending_reply.len != 0) {
                    const n = c.write_pty(pending_reply.ptr, @intCast(pending_reply.len));
                    if (n < 0) {
                        // The slave closed. Drain any final PTY output before EOF.
                        pending_reply = "";
                    } else pending_reply = pending_reply[@intCast(n)..];
                    continue;
                }
                const n = c.read_output(&output, output.len);
                if (n == c.read_again) continue;
                if (n <= 0) break;
                unread = output[0..@intCast(n)];
                for (&viewers, 0..) |*v, i| {
                    if (v.live() and !v.releasing) {
                        const ok = if (v.progressive) v.appendFramedOutput(unread) else v.appendOutput(unread);
                        if (!ok) v.detach(i, &controller);
                    }
                }
                // read_output has already fed these bytes to the grid.
                noticeChange(&viewers, &controller);
            },
            key_slot => if (controller) |owner| {
                if (viewers[owner].pending_key) |key| {
                    // A closed slave takes no input: drop the key, as the pending reply above, before PTY EOF.
                    if (c.write_pty(&.{key}, 1) != 0) viewers[owner].pending_key = null;
                }
            },
            resume_slot => {
                var body: [4097]u8 = undefined;
                const n = c.resume_receive(&body, body.len);
                if (n > 0 and n < body.len) resumeBody(body[0..@intCast(n)]);
            },
            2...viewer_count + 1 => |index| {
                const i: usize = @intCast(index - 2);
                if (viewers[i].mode == .verifying) {
                    const answer = c.host_check_answer(viewers[i].check.answer);
                    if (answer != -2) viewers[i].finishCheck(i, &controller, &record, launch, answer);
                    continue;
                }
                if (viewers[i].end != 0) {
                    if (!viewers[i].flush()) viewers[i].detach(i, &controller);
                    continue;
                }
                // Do not hold keyboard turns behind a backpressured terminal reply.
                // Close the grant so a later reconnect cannot drain old keystrokes.
                if (viewers[i].mode == .keyboard and pending_reply.len != 0) {
                    viewers[i].detach(i, &controller);
                    continue;
                }
                const size_busy = for (&viewers, 0..) |v, slot| {
                    if (v.mode == .size or (v.live() and controller == slot)) break true;
                } else false;
                const resizer = viewers[i].mode == .size or viewers[i].live();
                const kept = viewers[i].command(i, &controller, &record, launch, size_busy);
                if (c.grid_size() != size) {
                    size = c.grid_size();
                    // The sender asked for its own repaint, or got the new grid with its grant.
                    for (&viewers, 0..) |*other, slot| {
                        if (slot != i and other.live()) {
                            other.same_width = false;
                            other.oweRepaint();
                        }
                    }
                }
                if (viewers[i].injected_len > 0) {
                    const injected = viewers[i].output[0..viewers[i].injected_len];
                    for (&viewers, 0..) |*other, slot| {
                        if (slot != i and other.live() and !other.releasing) {
                            const ok = if (other.progressive) other.appendFramedOutput(injected) else other.appendOutput(injected);
                            if (!ok) other.detach(slot, &controller);
                        }
                    }
                    noticeChange(&viewers, &controller);
                }
                if (viewers[i].detach_controller) {
                    if (controller) |owner| {
                        if (owner != i) viewers[owner].release(owner, &controller);
                    }
                    for (&viewers, 0..) |*other, slot| {
                        if (slot != i and other.mode == .size) other.detach(slot, &controller);
                    }
                }
                if (!kept) {
                    viewers[i].detach(i, &controller);
                } else if (resizer or (viewers[i].mode == .screen and controller == i)) {
                    // A resize changes the grid without PTY output. An extra notice costs one snapshot.
                    noticeChange(&viewers, &controller);
                }
            },
            else => return error.PollFailed,
        }
    }
    if (record.endActive()) publish(&viewers, &controller, &record);
    drainFinalOutput(&viewers, &controller);
    if (Observer != void) try Observer.check(&viewers, controller);
}

// The host drops a watch that has sent no status row after two seconds and asks again. The
// answer at this deadline has to reach it before that, or a session whose check keeps stalling
// would never be listed.
const check_ms = 1500;
// A released controller that has not taken its trailer by then is closed anyway.
const release_ms = 1000;
const reap_ms = 50;
// Long enough that a program which redraws at least every second keeps its pages, short enough
// that a session waiting for its user gives them back within two seconds.
const rest_ms = 1000;

// Input bound for the PTY stays in its socket buffer while the PTY owes a terminal reply or a held keystroke.
fn waitsForPty(v: *const Viewer, key_held: bool, reply_owed: bool) bool {
    if (v.pending_key != null) return true;
    return switch (v.mode) {
        .screen => reply_owed,
        .input, .raw_input => reply_owed or key_held,
        .keyboard => key_held,
        else => false,
    };
}

fn milliseconds() ?i64 {
    const now = c.monotonic_ms();
    return if (now < 0) null else now;
}

// After PTY EOF a healthy reader can still have final bytes in its FIFO.
// Share a single deadline across all viewers, including a stalled reader.
fn drainFinalOutput(viewers: *[viewer_count]Viewer, controller: *?usize) void {
    const deadline = (milliseconds() orelse return) + 250;
    while (true) {
        var fds: [viewer_count]c_int = @splat(-1);
        var queued = false;
        for (viewers, 0..) |*v, i| {
            if (v.end != 0) {
                fds[i] = v.fd;
                queued = true;
            }
        }
        if (!queued) return;
        const remaining = deadline - (milliseconds() orelse return);
        if (remaining <= 0) return;
        const ready = c.poll_ready(&fds, fds.len, (1 << viewer_count) - 1, @intCast(remaining));
        if (ready == -2 or ready == -3) continue;
        if (ready < 0) return;
        const i: usize = @intCast(ready);
        if (!viewers[i].flush()) viewers[i].detach(i, controller);
    }
}
