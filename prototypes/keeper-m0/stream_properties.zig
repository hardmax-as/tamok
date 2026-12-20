//! Garbage streams into the keeper's production frame path and its OSC 7501/7577 parsers.
//!
//! Every case is a byte string decoded by a small deterministic program (`Source`), so the
//! native fuzzer, the seeded generator and a checked-in regression file all replay the exact
//! same stream. A case that fails a property is written to testdata/regressions/<target>/;
//! the input of the running case is kept as pending-<test>.bin until it passes, so a crash leaves it
//! behind. The replay test runs every .bin file there on each fast run.
const std = @import("std");
const keeper = @import("keeper.zig");
const history = @import("history.zig");
const status = @import("program_status.zig");
const resume_osc = @import("program_resume.zig");
const doubles = @import("testdata/keeper_doubles.zig");
const options = @import("build_options");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

comptime {
    _ = doubles;
}

extern fn stream_pair(pair: *[2]c_int) c_int;
extern fn stream_readable(fd: c_int) c_int;
extern fn stream_send(fd: c_int, bytes: [*]const u8, count: c_long) c_long;
extern fn stream_hangup(fd: c_int) void;
extern fn stream_close(fd: c_int) void;

const Target = enum { frames, osc };

/// How deep the seeded cases reach, so the properties cannot pass vacuously.
const Reach = struct {
    modes: std.EnumSet(@FieldType(keeper.Viewer, "mode")) = .empty,
    calls: usize = 0,
    rejected: usize = 0,
    pty_writes: usize = 0,
    texts: usize = 0,
    resizes: usize = 0,
    reports: usize = 0,
    rejected_reports: usize = 0,
    resumes: usize = 0,
};
var reach: Reach = .{};

/// Decodes a case. Past its end every read is zero, so any byte string is a valid program.
const Source = struct {
    bytes: []const u8,
    pos: usize = 0,

    fn more(s: *const Source) bool {
        return s.pos < s.bytes.len;
    }

    fn byte(s: *Source) u8 {
        if (s.pos >= s.bytes.len) return 0;
        s.pos += 1;
        return s.bytes[s.pos - 1];
    }

    fn word(s: *Source) u16 {
        const high: u16 = s.byte();
        return high << 8 | s.byte();
    }

    fn take(s: *Source, n: usize) []const u8 {
        const end = @min(s.bytes.len, s.pos + n);
        defer s.pos = end;
        return s.bytes[s.pos..end];
    }
};

// ---------------------------------------------------------------------------------------------
// Frame streams through Viewer.command, the keeper's per-connection state machine. read_frame
// is the production C reader; the C calls behind it are the doubles in testdata.

const commands = "HADLSZJCWRMGKXIUBTFQ\x00\xff";
const header_lengths = [_]u16{ 0, 1, 2, 3, 4, 255, 1023, 1024, 4096, 8191, 8192, 8193, 65535 };
const payload_sizes = [_]usize{ 0, 1, 2, 3, 1022, 1023, 1024, 8191, 8192, 8193, 20000 };
const max_stream = 1 << 18;

var viewer_output: keeper.OutputBuffer = undefined;
var frame_records: status.Records = undefined;
var stream: [max_stream]u8 = undefined;
var history_ready = false;

const FrameCase = struct {
    viewer: keeper.Viewer,
    controller: ?usize,
    launch: keeper.Launch,
    size_busy: bool,
    peer: c_int,
    pending: usize = 0,
    delivered: usize = 0,
    calls: usize = 0,
    closed: bool = false,

    fn append(case: *FrameCase, bytes: []const u8) void {
        const n = @min(bytes.len, stream.len - case.pending);
        @memcpy(stream[case.pending..][0..n], bytes[0..n]);
        case.pending += n;
    }

    fn header(case: *FrameCase, version: u8, command: u8, argument: u16) void {
        case.append(&.{ version, command, @truncate(argument >> 8), @truncate(argument) });
    }

    fn appendFill(case: *FrameCase, count: usize, value: u8) void {
        const n = @min(count, stream.len - case.pending);
        @memset(stream[case.pending..][0..n], value);
        case.pending += n;
    }

    /// Sends the pending bytes in chunks of `chunk` (0: as much as the socket takes) and lets
    /// the keeper read whenever its poll loop would. False once the keeper ended the stream.
    fn deliver(case: *FrameCase, chunk: usize) !bool {
        var offset: usize = 0;
        defer {
            std.mem.copyForwards(u8, stream[0 .. case.pending - offset], stream[offset..case.pending]);
            case.pending -= offset;
        }
        while (offset < case.pending) {
            const want = if (chunk == 0) case.pending - offset else @min(chunk, case.pending - offset);
            const sent = stream_send(case.peer, stream[offset..].ptr, @intCast(want));
            try expect(sent >= 0);
            offset += @intCast(sent);
            case.delivered += @intCast(sent);
            if (!try case.drain()) return false;
        }
        return true;
    }

    fn drain(case: *FrameCase) !bool {
        if (case.closed) return false;
        while (stream_readable(case.viewer.fd) == 1) {
            if (!try case.step()) {
                case.closed = true;
                return false;
            }
        }
        return true;
    }

    fn step(case: *FrameCase) !bool {
        // Every call consumes at least one byte or ends the stream, so more calls than bytes is a hang.
        case.calls += 1;
        if (case.calls > case.delivered + 2) return error.ReaderMadeNoProgress;
        const before = case.viewer;
        const effects = doubles.effects;
        const controller = case.controller;
        const offers = doubles.managed_offers;
        var kept = case.viewer.command(0, &case.controller, &frame_records, case.launch, case.size_busy);
        reach.calls += 1;
        reach.modes.insert(case.viewer.mode);
        if (kept and case.viewer.mode == .verifying) {
            // The event loop's part: it passes on the child's answer, or refuses at the deadline
            // of a child that has none.
            const answer = doubles.host_check_answer(case.viewer.check.answer);
            case.viewer.finishCheck(0, &case.controller, &frame_records, case.launch, if (answer == -2) 0 else answer);
            reach.modes.insert(case.viewer.mode);
            kept = case.viewer.mode == .status;
        }
        try expectEqual(doubles.children.started, doubles.children.ended);
        // A watcher is offered more than reading only on the answer of a child that named the
        // host: never without a child, and never on a child's silence.
        if (doubles.managed_offers != offers and case.launch == .managed_shell)
            try expect(doubles.verified != 0 and doubles.child == .answers);
        if (!kept) reach.rejected += 1;
        try checkViewer(case, kept);
        if (!kept) {
            // A stream the keeper rejects or ends changes nothing in the session, except a
            // one-shot command (C/R/M) whose payload this call completed.
            if (before.mode == .raw_input) {
                try expect(case.launch != .fixture and (case.launch == .shell or doubles.verified != 0));
                try expect(doubles.effects.pty_writes <= effects.pty_writes + 1);
            } else {
                try expectEqual(effects.pty_writes, doubles.effects.pty_writes);
            }
            if (before.mode == .display_print) {
                try expect(case.launch != .fixture and (case.launch == .shell or doubles.verified != 0));
                try expect(doubles.effects.displays <= effects.displays + 1);
            } else {
                try expectEqual(effects.displays, doubles.effects.displays);
            }
            try expectEqual(effects.keys, doubles.effects.keys);
            try expectEqual(effects.resizes, doubles.effects.resizes);
            try expectEqual(effects.cols, doubles.effects.cols);
            try expectEqual(effects.rows, doubles.effects.rows);
            try expectEqual(controller, case.controller);
            if (before.mode == .input) {
                try expect(doubles.effects.texts <= effects.texts + 1);
            } else {
                try expectEqual(effects.texts, doubles.effects.texts);
            }
        }
        return kept;
    }
};

fn checkViewer(case: *const FrameCase, kept: bool) !void {
    const v = &case.viewer;
    if (kept) try expect(v.used >= 0 and v.used < 4);
    // Fixed storage only: every declared length fits the viewer's own buffer.
    try expect(v.received <= v.length);
    try expect(v.length <= 8192 and v.length <= v.output.len);
    try expect(v.begin <= v.end and v.end <= v.output.len);
    switch (v.mode) {
        .input => {
            try expect(v.length >= 1 and v.length <= 1023);
            try expectEqual(@as(?usize, 0), case.controller);
        },
        .keyboard => try expectEqual(@as(?usize, 0), case.controller),
        .size => try expect(case.launch == .sized_shell),
        .screen => if (case.launch == .sized_shell) {
            try expectEqual(@as(?usize, 0), case.controller);
            try expect(doubles.verified != 0 and !case.size_busy);
        },
        else => {},
    }
    // The keeper never writes more to the PTY than it was sent.
    try expect(doubles.effects.pty_bytes <= case.delivered);
}

/// A header length: mostly the boundaries around the limits, sometimes any 16-bit value.
fn length(src: *Source) u16 {
    const choice = src.byte();
    return if (choice < 0xc0) header_lengths[choice % header_lengths.len] else src.word();
}

/// A purpose the launch allows in seven cases in eight, else any (see `open`).
fn choose(launch: keeper.Launch, choice: u8) u8 {
    if (choice & 7 == 0) return (choice >> 3) % 10;
    const allowed: []const u8 = switch (launch) {
        .managed_shell => &.{ 0, 1, 2, 3, 4, 6, 7, 8, 9 },
        .sized_shell => &.{ 0, 1, 2, 5, 6, 7, 8, 9 },
        .fixture, .shell => &.{ 3, 4, 6, 7, 8, 9 },
    };
    return allowed[(choice >> 3) % allowed.len];
}

/// The frame that opens a connection: a keyboard or command grant, a screen, a size grant, a
/// change watch, a status watch, or a one-shot snapshot, detail or history read.
fn open(case: *FrameCase, src: *Source, purpose: u8) void {
    switch (purpose) {
        0, 1 => case.header(1, 'J', src.byte() & 1),
        2 => {
            const n: u16 = if (src.byte() & 3 == 0) length(src) else 1 + src.word() % 1023;
            case.header(1, 'C', n);
            case.appendFill(if (src.byte() & 3 == 0) payload_sizes[src.byte() % payload_sizes.len] else n, src.byte());
        },
        3, 4 => {
            if (case.launch != .fixture and src.byte() & 3 == 0) {
                case.header(1, 'N', 0);
                const cols: u16 = if (src.byte() & 3 == 0) src.word() else 1 + src.word() % 500;
                const rows: u16 = if (src.byte() & 3 == 0) src.word() else 1 + src.word() % 200;
                var dim: [4]u8 = undefined;
                std.mem.writeInt(u16, dim[0..2], cols, .big);
                std.mem.writeInt(u16, dim[2..4], rows, .big);
                case.append(&dim);
            } else {
                case.header(1, 'A', 0);
                case.header(1, 'G', 0);
            }
        },
        5 => case.header(1, 'Z', 0),
        6 => case.header(1, 'S', 1),
        7 => case.append(&.{ 1, 'W', 1, src.byte() % 6 }),
        8 => {
            case.header(1, 'H', 0);
            case.append(src.take(8));
        },
        else => case.append(&.{ 1, if (src.byte() & 1 == 0) 'D' else 'S', src.byte() & 3, 0 }),
    }
}

/// The next frame the connection's purpose allows, sometimes with a length at a boundary.
fn next(case: *FrameCase, src: *Source, purpose: u8) void {
    switch (purpose) {
        0, 1 => {
            if (src.byte() & 7 == 0) return case.header(1, 'S', 0);
            const n: u16 = if (src.byte() & 3 == 0) length(src) else 1 + @as(u16, src.byte());
            case.header(1, 'I', n);
            case.appendFill(if (src.byte() & 7 == 0) payload_sizes[src.byte() % payload_sizes.len] else n, src.byte());
        },
        3, 4 => {
            // G takes control, then mostly typing: K in the fixture, I in a shell.
            const typing: u8 = if (case.launch == .fixture) 'K' else 'I';
            const pick = src.byte() % 9;
            if (pick == 8) {
                case.header(1, 'Q', 0);
                const cols: u16 = if (src.byte() & 3 == 0) src.word() else 1 + src.word() % 500;
                const rows: u16 = if (src.byte() & 3 == 0) src.word() else 1 + src.word() % 200;
                var dim: [4]u8 = undefined;
                std.mem.writeInt(u16, dim[0..2], cols, .big);
                std.mem.writeInt(u16, dim[2..4], rows, .big);
                case.append(&dim);
                return;
            }
            const command: u8 = switch (pick) {
                0 => 'G',
                1, 2 => 'R',
                7 => "GRKI"[src.byte() % 4],
                else => typing,
            };
            case.append(&.{ 1, command, src.byte(), if (src.byte() & 7 == 0) src.byte() else 0 });
        },
        5 => case.append(&.{ 1, 'R', src.byte(), src.byte() }),
        6 => case.header(1, 'S', 0),
        else => case.append(src.take(1 + src.byte() % 4)),
    }
}

fn runFrames(input: []const u8) !void {
    var src: Source = .{ .bytes = input };
    if (!history_ready) history_ready = history.reserve();
    try expect(history_ready);
    frame_records.init();
    doubles.effects = .{};
    defer {
        reach.pty_writes += doubles.effects.pty_writes;
        reach.texts += doubles.effects.texts;
        reach.resizes += doubles.effects.resizes;
    }
    const launches = std.enums.values(keeper.Launch);
    const launch = launches[src.byte() % launches.len];
    // Mostly the ordinary case: a verified host and a free grant. Each exception is one in eight.
    const flags = src.byte();
    doubles.verified = @intFromBool(flags & 7 != 0);
    doubles.child = switch (flags % 5) {
        0 => .none,
        2 => .silent,
        3 => .stalled,
        else => .answers,
    };
    doubles.children = .{};
    var pair: [2]c_int = undefined;
    try expectEqual(@as(c_int, 0), stream_pair(&pair));
    defer stream_close(pair[0]);
    defer stream_close(pair[1]);
    var case: FrameCase = .{
        .viewer = .{ .fd = pair[0], .output = &viewer_output },
        .controller = if ((flags >> 3) & 7 == 0) 1 else null, // Another connection holds the grant.
        .launch = launch,
        .size_busy = (flags >> 6) == 0,
        .peer = pair[1],
    };
    // The opening frame gives the connection its purpose; later operations mostly send the next
    // frame that purpose allows, with garbage, odd payload sizes, split points and disconnects
    // in between. Garbage ends a stream, so the seeded cases keep it rare; the fuzzer finds the rest.
    const purpose = choose(launch, src.byte());
    switch (src.byte() % 8) {
        // One stream in eight opens with garbage instead.
        0 => case.append(src.take(src.byte())),
        1 => case.header(if (src.byte() & 7 == 0) src.byte() else 1, commands[src.byte() % commands.len], length(&src)),
        else => open(&case, &src, purpose),
    }
    var drop = false;
    while (src.more()) {
        switch (src.byte() % 16) {
            0 => case.append(src.take(src.byte())),
            1 => {
                const version: u8 = if (src.byte() & 7 == 0) src.byte() else 1;
                case.header(version, commands[src.byte() % commands.len], length(&src));
            },
            2 => case.appendFill(payload_sizes[src.byte() % payload_sizes.len], src.byte()),
            3 => open(&case, &src, src.byte() % 10), // Any opening frame, again or for another mode.
            4...9 => next(&case, &src, purpose),
            10...12 => if (!try case.deliver(src.byte())) return,
            13 => {
                // Disconnect, with or without the bytes still queued.
                drop = src.byte() & 1 == 1;
                break;
            },
            else => if (!try case.deliver(0)) return,
        }
    }
    if (!drop and !try case.deliver(0)) return;
    stream_hangup(case.peer);
    _ = try case.drain();
    // After the peer is gone the keeper must have ended the stream.
    try expect(case.closed);
}

// ---------------------------------------------------------------------------------------------
// Terminal output through the status scanner, handled as keeper.run handles its events.

const token = "0123456789abcdef0123456789abcdef";
const now: i64 = 1_795_543_200;
const osc_sizes = [_]usize{ 0, 1, 2, 64, 1024, 4089, 4090, 4091, 4092, 4093, 4094, 5000 };
const states = [_][]const u8{ "idle", "working", "blocked", "done", "error", "clear", "unlisted", "" };
const ids = [_][]const u8{ "", "a", "agent/sub", "a/b/c/d/e/f/g/h", "a/b/c/d/e/f/g/h/i", "bad id", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "-", "a//b" };
const controls = [_][]const u8{
    "\x1b",  "\x07",  "\x1b\\", "\x18",    "\x1a",       "\x1b]",      "\x1b[",
    "\x1bP", "\x1bc", "\x1b[c", "\x1b[0c", "\x1b]7501;", "\x1b]7577;", "\x1b]133;A\x07",
};

var records: status.Records = undefined;
var osc_body: [6000]u8 = undefined;
var resume_out: [8192]u8 = undefined;

const OscCase = struct {
    scanner: status.Scanner = .{},

    fn feed(case: *OscCase, bytes: []const u8) !void {
        for (bytes) |b| {
            const event = case.scanner.feed(b);
            try expect(case.scanner.used <= case.scanner.payload.len + 1);
            try handle(event orelse continue);
        }
    }
};

fn handle(event: status.Event) !void {
    switch (event) {
        .report => |body| {
            try expect(body.len <= 4096);
            const before = observe();
            if (records.replace(body)) {
                reach.reports += 1;
            } else {
                reach.rejected_reports += 1;
                try expectEqual(before, observe());
            }
        },
        .prompt => _ = records.endActive(),
        .reset => _ = records.clear(),
        .reply => |bytes| try expect(std.mem.startsWith(u8, bytes, "\x1b]7501;?") or
            std.mem.eql(u8, bytes, "\x1b[?62;22c")),
        .program_resume => |body| {
            try expect(body.len <= 4096);
            if (resume_osc.parse(body, token, now, &resume_out)) |report| {
                reach.resumes += 1;
                try expect(report.data.len <= resume_out.len);
            }
        },
    }
}

/// Everything a viewer can read from the records: the summary and every detail row.
fn observe() u64 {
    var hasher = std.hash.Wyhash.init(0);
    var row: [status.max_row_bytes]u8 = undefined;
    hasher.update(records.summary(&row));
    var detail: [status.max_detail_bytes]u8 = undefined;
    var i: usize = 0;
    while (i <= records.count and i < 256) : (i += 1) hasher.update(records.detail(@intCast(i), &detail));
    hasher.update(std.mem.asBytes(&records.count));
    return hasher.final();
}

const name_bytes = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.+-,/=";

/// A field value: from the bytes the status grammar accepts in three cases in four, else raw.
fn words(src: *Source, buffer: []u8) []const u8 {
    const raw = src.byte() & 3 == 0;
    const n = src.byte() % buffer.len;
    for (buffer[0..n]) |*b| {
        const pick = src.byte();
        b.* = if (raw) pick else name_bytes[pick % name_bytes.len];
    }
    return buffer[0..n];
}

/// A msg value: base64 of printable text in three cases in four, else raw field bytes.
fn message(src: *Source, buffer: *[160]u8) []const u8 {
    if (src.byte() & 3 == 0) return words(src, buffer);
    var text: [96]u8 = undefined;
    const n = src.byte() % text.len;
    for (text[0..n]) |*b| b.* = 0x20 + src.byte() % 0x5f;
    return std.base64.standard.Encoder.encode(buffer, text[0..n]);
}

fn terminator(case: *OscCase, choice: u8) !void {
    try case.feed(switch (choice % 6) {
        0 => "\x07",
        1 => "\x1b\\",
        2 => "", // Unterminated.
        3 => "\x1bX", // ESC followed by something other than a backslash.
        4 => "\x18",
        else => "\x1b]",
    });
}

fn runOsc(input: []const u8) !void {
    var src: Source = .{ .bytes = input };
    records.init();
    var case: OscCase = .{};
    while (src.more()) {
        const op = src.byte() % 8;
        switch (op) {
            0, 1 => try case.feed(src.take(src.byte())),
            2 => try case.feed(controls[src.byte() % controls.len]),
            3, 4 => {
                // An OSC 7501 or 7577 sequence with a garbage body of a chosen size.
                try case.feed(if (op == 3) "\x1b]7501;" else "\x1b]7577;");
                const size = osc_sizes[src.byte() % osc_sizes.len];
                const fill = src.take(size);
                @memcpy(osc_body[0..fill.len], fill);
                @memset(osc_body[fill.len..size], src.byte());
                try case.feed(osc_body[0..size]);
                try terminator(&case, src.byte());
            },
            5 => {
                // A report from the field grammar, valid or not.
                var buffer: [512]u8 = undefined;
                var app: [40]u8 = undefined;
                var msg: [160]u8 = undefined;
                const body = std.fmt.bufPrint(&buffer, "state={s}:id={s}:progress={d}:app={s}:msg={s}", .{
                    states[src.byte() % states.len], ids[src.byte() % ids.len], src.byte(),
                    words(&src, &app),               message(&src, &msg),
                }) catch unreachable;
                try case.feed("\x1b]7501;");
                try case.feed(body);
                try terminator(&case, src.byte() & 1);
            },
            6 => {
                // An authenticated OSC 7577 report with garbage fields after the required ones.
                var buffer: [4096]u8 = undefined;
                const skew: i64 = if (src.byte() & 7 == 0) @as(i64, src.byte()) - 128 else @as(i64, src.byte() % 121) - 60;
                const fields = std.fmt.bufPrint(&buffer, "pid={d}:time={d}:{s}", .{
                    src.word(), now + skew, src.take(@min(src.word(), 3800)),
                }) catch unreachable;
                var hash = std.crypto.hash.sha2.Sha256.init(.{});
                hash.update(fields);
                hash.update(":");
                hash.update(token);
                const mac = std.fmt.bytesToHex(hash.finalResult(), .lower);
                try case.feed("\x1b]7577;");
                try case.feed(fields);
                try case.feed(":mac=");
                try case.feed(&mac);
                try terminator(&case, if (src.byte() & 7 == 0) src.byte() else src.byte() & 1);
            },
            else => try case.feed(if (src.byte() & 1 == 0) "\x1b]0;title\x07" else "\x1b]7501;?\x07"),
        }
    }
    // Whatever came before, CAN returns the scanner to ground and a report still lands.
    try case.feed("\x18\x1b]7501;state=working:id=resync:progress=5");
    const last = case.scanner.feed('\x07') orelse return error.ScannerDidNotRecover;
    try expect(last == .report);
    try expect(records.replace(last.report));
    var detail: [status.max_detail_bytes]u8 = undefined;
    try expect(std.mem.startsWith(u8, records.detail(@intCast(records.count - 1), &detail), "resync\tworking\t"));
}

// ---------------------------------------------------------------------------------------------
// Running, saving and replaying cases.

fn run(target: Target, input: []const u8) !void {
    switch (target) {
        .frames => try runFrames(input),
        .osc => try runOsc(input),
    }
}

var regressions: ?std.Io.Dir = null;

fn regressionDir() !std.Io.Dir {
    if (regressions) |dir| return dir;
    const io = std.testing.io;
    // Relative to the build root, where the build runs every test step (see build.zig).
    const dir = try std.Io.Dir.cwd().openDir(io, options.regressions, .{});
    for (std.enums.values(Target)) |target| try dir.createDirPath(io, @tagName(target));
    regressions = dir;
    return dir;
}

fn path(buffer: []u8, target: Target, name: []const u8) []const u8 {
    return std.fmt.bufPrint(buffer, "{s}/{s}.bin", .{ @tagName(target), name }) catch unreachable;
}

/// Runs one case. Its input stays in pending-<source>.bin until it passes, one file per test,
/// because the runner restarts the binary after a crash. A failing input is saved under its
/// hash so it can be checked in.
fn runCase(target: Target, source: []const u8, input: []const u8) !void {
    const io = std.testing.io;
    const dir = try regressionDir();
    var name: [64]u8 = undefined;
    var label: [32]u8 = undefined;
    const pending = path(&name, target, std.fmt.bufPrint(&label, "pending-{s}", .{source}) catch unreachable);
    try dir.writeFile(io, .{ .sub_path = pending, .data = input });
    run(target, input) catch |err| {
        var hex: [16]u8 = undefined;
        _ = std.fmt.bufPrint(&hex, "{x:0>16}", .{std.hash.Wyhash.hash(0, input)}) catch unreachable;
        var saved: [64]u8 = undefined;
        const failing = path(&saved, target, &hex);
        dir.writeFile(io, .{ .sub_path = failing, .data = input }) catch {};
        std.debug.print("{s} case failed ({s}); input saved to testdata/regressions/{s}\n", .{ @tagName(target), @errorName(err), failing });
        return err;
    };
    try dir.deleteFile(io, pending);
}

test "checked-in regression inputs replay" {
    const io = std.testing.io;
    const root = try regressionDir();
    for (std.enums.values(Target)) |target| {
        var dir = try root.openDir(io, @tagName(target), .{ .iterate = true });
        defer dir.close(io);
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".bin")) continue;
            const input = try dir.readFileAlloc(io, entry.name, std.testing.allocator, .limited(1 << 20));
            defer std.testing.allocator.free(input);
            errdefer std.debug.print("regression {s}/{s} failed\n", .{ @tagName(target), entry.name });
            try run(target, input);
        }
    }
}

test "seeded garbage streams through the frame reader and the status parser" {
    reach = .{};
    var input: [4096]u8 = undefined;
    for ([_]u64{ 165, 7501, 7577 }) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        for (0..400) |_| {
            const n = random.uintLessThan(usize, input.len);
            random.bytes(input[0..n]);
            try runCase(.frames, "seeded", input[0..n]);
        }
        for (0..800) |_| {
            const n = random.uintLessThan(usize, input.len);
            random.bytes(input[0..n]);
            try runCase(.osc, "seeded", input[0..n]);
        }
    }
    // The streams must reach every viewer mode and every kind of effect, or the properties
    // above would hold vacuously. The seeds are fixed, so these counts are too.
    try expectEqual(std.enums.values(@FieldType(keeper.Viewer, "mode")).len, reach.modes.count());
    try expect(reach.calls >= 3000 and reach.rejected >= 1000);
    try expect(reach.pty_writes >= 80 and reach.texts >= 20 and reach.resizes >= 1);
    try expect(reach.reports >= 60 and reach.rejected_reports >= 500 and reach.resumes >= 10);
}

test "garbage frame streams" {
    try std.testing.fuzz({}, fuzzFrames, .{});
}

fn fuzzFrames(_: void, smith: *std.testing.Smith) !void {
    var input: [4096]u8 = undefined;
    const n = smith.slice(&input);
    try runCase(.frames, "fuzz", input[0..n]);
}

test "garbage terminal output" {
    try std.testing.fuzz({}, fuzzOsc, .{});
}

fn fuzzOsc(_: void, smith: *std.testing.Smith) !void {
    var input: [4096]u8 = undefined;
    const n = smith.slice(&input);
    try runCase(.osc, "fuzz", input[0..n]);
}
