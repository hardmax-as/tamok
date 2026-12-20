// The Zig shell owns retention policy. C keeps Ghostty handles and Darwin fds.
const std = @import("std");

const chunk_bytes = 32768;
const per_session = 4;
const io = @import("io.zig");
const history_ring = @import("history_ring.zig");
const Ring = history_ring.Ring;
const Slots = io.HistorySlots;
var ring: Ring = undefined;
// Idle blocks of the ring are packed in place. A block is sixteen pages, so rounding a packed
// block up to whole pages costs about a tenth of the saving.
const block_bytes = 262144;
// A block is packed as four pieces, and the event loop looks for input between them. Input that
// arrives while a piece is packed waits for that piece, a quarter of a block.
const piece_bytes = 65536;
// A block is packed each time the event loop has had nothing to handle for this long, counted
// from the end of the last handler. A burst of output is not slowed.
const quiet_ms = 20;
var lull = history_ring.Lull{ .ms = quiet_ms };
const max_ring_bytes = 64 * 1024 * 1024;
const lag_bytes = 65536;
var stored: [max_ring_bytes / block_bytes]u32 = @splat(0);
var blocks: history_ring.Blocks = undefined;
var packs = false;
var spill = false;

var pending: [chunk_bytes]u8 = undefined;
var used: usize = 0;
var failed = false;

pub fn reserve() bool {
    var capacity: usize = 0;
    const memory = io.reserve_history(&capacity, acceptRow, replaceTail) orelse return false;
    ring = .{ .bytes = memory[0..capacity] };
    // A budget of a few blocks stays plain.
    packs = capacity >= 4 * block_bytes and capacity <= max_ring_bytes;
    return true;
}

// Whether a quiet poll has a block to pack. Before the first one, that is a ring with a block
// of rows behind the lag.
fn packable() bool {
    if (ring.blocks != null) return ring.waiting();
    return packs and ring.end - ring.first >= block_bytes + lag_bytes;
}

// The codec is loaded and the work memory reserved when the first block is ready, so a session
// with little history pays for neither. A ring whose work memory is refused stays plain.
fn startPacking() void {
    packs = false;
    const work = io.history_pack_reserve(block_bytes) orelse return;
    const capacity = ring.bytes.len;
    blocks = .{
        .size = block_bytes,
        .piece = piece_bytes,
        .lag = lag_bytes,
        .stored = stored[0 .. (capacity + block_bytes - 1) / block_bytes],
        .plain = work[0..block_bytes],
        .scratch = work[block_bytes .. 2 * block_bytes],
        .pack = io.history_pack,
        .unpack = io.history_unpack,
        .release = io.history_release,
        .reuse = io.history_reuse,
    };
    ring.startPacking(&blocks);
}

pub fn startSpill() void {
    spill = io.history_store_open();
}

pub fn close() void {
    io.history_store_close();
}

fn replaceTail(rows: usize) callconv(.c) void {
    ring.replaceTail(rows);
}

const LongRow = struct {
    length: usize,
    written: usize = 0,
    previous: u8 = 0,

    fn write(context: *anyopaque, bytes: [*]const u8, n: usize) callconv(.c) bool {
        const row: *LongRow = @ptrCast(@alignCast(context));
        if (n > row.length - row.written) return false;
        for (bytes[0..n]) |byte| {
            if (byte < 32 or byte == 127 or (row.previous == 0xc2 and byte & 0xe0 == 0x80)) return false;
            row.previous = byte;
        }
        ring.writeAt(ring.end + row.written, bytes[0..n]);
        row.written += n;
        return true;
    }
};

fn acceptRow(input: ?[*]const u8, n: usize, reflow: bool) callconv(.c) bool {
    const bytes = input orelse {
        // The legacy chunk store cannot publish records larger than one chunk.
        if (!reflow) spill = false;
        if (n >= ring.bytes.len) {
            ring.first = ring.end;
            ring.append("[row exceeds history budget]\n");
            return true;
        }
        ring.makeRoom(n + 1);
        var row = LongRow{ .length = n };
        if (io.stream_history_row(LongRow.write, &row) and row.written == n) {
            ring.writeAt(ring.end + n, "\n");
            ring.commit(n + 1);
        } else ring.append("[invalid rendered row]\n");
        return true;
    };
    ring.append(bytes[0..n]);
    if (!spill or reflow) return true;
    spill = queueSpill(bytes, n);
    return true;
}

fn queueSpill(bytes: [*]const u8, n: usize) bool {
    if (failed or n == 0 or n > pending.len or bytes[n - 1] != '\n') return false;
    if (n > pending.len - used) {
        _ = flushSpill();
        // Freeze the prefix on overflow. Its last batch may still be waiting
        // for the store lock and gets the same idle retries as usual.
        if (failed or n > pending.len - used) return false;
    }
    @memcpy(pending[used..][0..n], bytes[0..n]);
    used += n;
    return true;
}

// The event loop's clock, which the keeper simulator replaces with its own.
fn clock() ?i64 {
    const now = io.monotonic_ms();
    return if (now < 0) null else now;
}

/// The timeout of the event loop's next poll. Without a clock nothing is packed.
pub fn flushForPoll() c_int {
    const retry = flushSpill();
    if (!packable()) return retry;
    const wait: c_int = @intCast(lull.wait(clock() orelse return retry));
    return if (retry < 0) wait else @min(retry, wait);
}

/// The event loop's poll returned an event.
pub fn ready() void {
    lull.ready();
}

/// The event loop has finished everything the last event asked for, including the PTY bytes it
/// read. The quiet period starts here.
pub fn settle() void {
    if (lull.handling) lull.settle(clock() orelse return);
}

/// The event loop did work that no poll announced.
pub fn busy() void {
    lull.busy(clock() orelse return);
}

/// The event loop's poll timed out. Packs one piece if the quiet period has passed: a poll that
/// another deadline cut short packs nothing. Loading the codec is a step of its own. Returns
/// whether it did a step, after which the loop looks for input before the next.
pub fn quiet() bool {
    if (!lull.due(clock() orelse return false) or !packable()) return false;
    var more = true;
    if (ring.blocks == null) startPacking() else more = ring.packStep() == .more;
    if (clock()) |after| lull.packed_at(after, more);
    return true;
}

// One nonblocking attempt per flush. A quiet PTY with unpublished rows wakes
// after 50 ms. No spin, sleep or lock-retry loop on a ready PTY or viewer.
fn flushSpill() c_int {
    if (used == 0) return -1;
    var slots: *const Slots = undefined;
    switch (io.history_try_write(&slots)) {
        0 => return 50,
        1 => {
            defer io.history_unlock();
            failed = !append(slots, pending[0..used]);
        },
        else => failed = true,
    }
    used = 0;
    return -1;
}

fn append(slots: *const Slots, batch: []const u8) bool {
    const pid = io.history_pid();
    var rows = batch;
    while (rows.len != 0) {
        var newest: ?usize = null;
        var oldest_owned: ?usize = null;
        var oldest: usize = 0;
        var owned: usize = 0;
        var sequence: u64 = 0;
        for (slots, 0..) |c, i| {
            sequence = @max(sequence, c.sequence);
            if (c.sequence < slots[oldest].sequence) oldest = i;
            if (c.pid != pid) continue;
            owned += 1;
            if (newest == null or c.sequence > slots[newest.?].sequence) newest = i;
            if (oldest_owned == null or c.sequence < slots[oldest_owned.?].sequence) oldest_owned = i;
        }
        if (newest) |i| {
            const room = @min(rows.len, chunk_bytes - slots[i].bytes);
            if (std.mem.findScalarLast(u8, rows[0..room], '\n')) |end| {
                if (!io.history_append(@intCast(i), rows.ptr, end + 1)) return false;
                rows = rows[end + 1 ..];
                continue;
            }
        }
        const victim = if (owned >= per_session) oldest_owned.? else oldest;
        if (sequence == std.math.maxInt(u64) or !io.history_reserve(@intCast(victim), sequence + 1)) return false;
    }
    return true;
}

fn copy(pid: c_int, buf: []u8) ?[]u8 {
    const slots = io.history_open_reader(pid) orelse return null;
    defer io.history_close_reader();
    var after: u64 = 0;
    var written: usize = 0;
    while (true) {
        var next: ?usize = null;
        for (slots, 0..) |c, i| {
            if (c.pid != pid or c.sequence <= after) continue;
            if (next == null or c.sequence < slots[next.?].sequence) next = i;
        }
        const i = next orelse return buf[0..written];
        const c = slots[i];
        if (c.bytes > buf.len - written or !io.history_read_slot(@intCast(i), buf[written..].ptr, c.bytes)) return null;
        written += c.bytes;
        after = c.sequence;
    }
}

pub fn read(arg: [:0]const u8) c_int {
    const pid = std.fmt.parseInt(c_int, arg, 10) catch return 2;
    var buf: [per_session * chunk_bytes]u8 = undefined;
    var text = copy(pid, &buf) orelse return 1;
    var it = (std.unicode.Utf8View.init(text) catch return 1).iterator();
    while (it.nextCodepoint()) |cp| {
        if ((cp < 32 and cp != '\n') or (cp >= 127 and cp <= 159)) return 1;
    }
    while (text.len != 0) {
        const sent = io.write_history_stdout(text.ptr, text.len);
        if (sent <= 0) return 1;
        text = text[@intCast(sent)..];
    }
    return 0;
}

pub const Watermark = struct {
    anchor: u64,
    available: u64,
};

/// Current history ring anchor and retained scrollback byte count (bounded by the 64 MiB ring).
pub fn watermark() Watermark {
    return .{
        .anchor = ring.end,
        .available = ring.end - ring.first,
    };
}

/// Read one bounded newest-first scrollback chunk ending at `cursor` and release any unpack buffer.
/// Returns null if eviction or a reflow moved `ring.first` past `cursor`.
pub fn scrollbackChunk(cursor: u64, out: []u8, max_rows: usize) ?history_ring.Ring.Page {
    const found = ring.page(cursor, out, max_rows);
    ring.rest();
    return found;
}

// H reply: version, command, current width, reserved, older byte cursor (BE),
// payload length (BE u32), then whole plain UTF-8 rows. An empty payload is a successful empty window.
pub fn packet(cursor: u64, out: []u8) ?usize {
    @memset(out[0..16], 0);
    out[0..2].* = .{ 1, 'H' };
    var screen_len: usize = 0;
    const data = out[16..];
    if (cursor == 0) {
        const n = io.capture_history_screen(data.ptr, @intCast(data.len), &out[2]);
        if (n == -2 or ring.first == ring.end) return 16;
        // A dense active grid may exceed the page by itself. Its separate
        // screen subscription stays available; the archive must remain readable.
        if (n >= 0) screen_len = @intCast(n);
    }
    const found = ring.page(if (cursor == 0) ring.end else cursor, data[screen_len..], 256);
    ring.rest();
    const page = found orelse return null;
    // The screen and rows belong to the same event-loop turn.
    std.mem.rotate(u8, data[0 .. screen_len + page.count], screen_len);
    std.mem.writeInt(u64, out[4..12], page.older, .big);
    const count = page.count + screen_len;
    std.mem.writeInt(u32, out[12..16], @intCast(count), .big);
    return 16 + count;
}
