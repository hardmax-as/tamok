// Absolute byte positions remain stable when a later PTY write wraps the ring.
const std = @import("std");
const builtin = @import("builtin");

/// Keeps the ring's idle blocks packed in place (TAM-145). The ring reads through `at` and `copy`
/// and writes through `writeAt`. Which blocks are packed never changes the bytes those return, so
/// the owner may call `packStep` whenever it has time.
///
/// A packed block starts with the packed length of each piece as a little-endian u16, followed
/// by the pieces.
pub const Blocks = struct {
    /// Bytes per block. The ring's last block is shorter when the budget is no multiple.
    size: usize,
    /// A block is packed as independent pieces of this many plain bytes, one for each call of
    /// `packStep`, so the owner can look for input between them.
    piece: usize,
    /// The newest bytes stay plain, so a reflow of recent rows seldom unpacks a block.
    lag: usize,
    /// Per block: zero for plain bytes, otherwise the packed length at the block's start.
    stored: []u32,
    /// One unpacked block, `loaded`.
    plain: []u8,
    /// Where a block is packed before the result replaces its plain bytes.
    scratch: []u8,
    loaded: ?usize = null,
    /// Blocks before this position have been offered to `pack`, or the writer has passed them again.
    sealed: u64 = 0,
    /// The block whose pieces are being packed into `scratch`, with the plain bytes read and the
    /// scratch bytes written so far.
    packing: ?usize = null,
    consumed: usize = 0,
    produced: usize = 0,
    /// Returns the packed length, or zero when the piece does not fit `room`.
    pack: *const fn (out: [*]u8, room: usize, in: [*]const u8, n: usize) callconv(.c) usize,
    unpack: *const fn (out: [*]u8, n: usize, in: [*]const u8, size: usize) callconv(.c) bool,
    /// Gives the whole pages inside the range back to the system. Their contents are lost.
    release: *const fn (memory: [*]u8, n: usize) callconv(.c) void,
    /// Takes a released range into use again. It must precede the first write to the range.
    reuse: *const fn (memory: [*]u8, n: usize) callconv(.c) void,
    /// `plain` costs memory from the first unpack until `rest` gives it back.
    cache: enum { untouched, in_use, given_back } = .untouched,
};

/// When the owner may pack: after its event loop has had nothing to handle for `ms`. The owner
/// calls `ready` when a poll returns an event, `settle` when it has finished everything that event
/// asked for, and `due` when a poll timed out. A poll that a signal interrupted is neither.
pub const Lull = struct {
    ms: i64,
    busy_at: i64 = 0,
    /// The loop has taken an event and not finished handling it.
    handling: bool = false,
    /// The last step left a block half packed, and nothing has arrived since.
    in_block: bool = false,

    pub fn ready(self: *Lull) void {
        self.handling = true;
        self.in_block = false;
    }

    /// The quiet period starts when the handling ends, however long it took.
    pub fn settle(self: *Lull, now: i64) void {
        if (!self.handling) return;
        self.handling = false;
        self.busy_at = now;
    }

    /// The loop did work no poll announced, such as answering a peer check at its deadline.
    pub fn busy(self: *Lull, now: i64) void {
        self.busy_at = now;
        self.in_block = false;
    }

    /// How long a poll that starts at `now` has to find nothing ready.
    pub fn wait(self: Lull, now: i64) i64 {
        if (self.in_block) return 0;
        return std.math.clamp(self.busy_at + self.ms - now, 0, self.ms);
    }

    /// Whether a poll that timed out at `now` has seen enough quiet for the next piece.
    pub fn due(self: Lull, now: i64) bool {
        return !self.handling and (self.in_block or now - self.busy_at >= self.ms);
    }

    /// A step of packing ended at `now`. With `more` pieces left in the block, the next follows
    /// as soon as a poll finds nothing ready. A finished block starts a new quiet period.
    pub fn packed_at(self: *Lull, now: i64, more: bool) void {
        self.in_block = more;
        if (!more) self.busy_at = now;
    }
};

pub const Ring = struct {
    bytes: []u8,
    first: u64 = 0,
    end: u64 = 0,
    blocks: ?*Blocks = null,

    fn index(self: Ring, pos: u64) usize {
        return @intCast(pos % self.bytes.len);
    }

    fn span(self: Ring, b: *const Blocks, k: usize) []u8 {
        const start = k * b.size;
        return self.bytes[start..@min(start + b.size, self.bytes.len)];
    }

    // The plain bytes of packed block `k`.
    fn load(self: Ring, b: *Blocks, k: usize) []const u8 {
        const block = self.span(b, k);
        const plain = b.plain[0..block.len];
        if (b.loaded != k) {
            if (b.cache == .given_back) b.reuse(b.plain.ptr, b.plain.len);
            b.cache = .in_use;
            if (!unpackBlock(b, plain, block[0..b.stored[k]])) {
                // Every row in the ring ends with a newline. Keep that true for a block that is lost.
                if (builtin.is_test) @panic("a packed history block did not unpack");
                @memset(plain, '\n');
            }
            b.loaded = k;
        }
        return plain;
    }

    fn unpackBlock(b: *const Blocks, plain: []u8, in: []const u8) bool {
        const count = (plain.len + b.piece - 1) / b.piece;
        var from = 2 * count;
        if (in.len < from) return false;
        var to: usize = 0;
        for (0..count) |i| {
            const n: usize = std.mem.readInt(u16, in[2 * i ..][0..2], .little);
            const want = @min(b.piece, plain.len - to);
            if (n == 0 or n > in.len - from) return false;
            if (!b.unpack(plain.ptr + to, want, in.ptr + from, n)) return false;
            from += n;
            to += want;
        }
        return from == in.len;
    }

    fn at(self: Ring, pos: u64) u8 {
        const i = self.index(pos);
        const b = self.blocks orelse return self.bytes[i];
        const k = i / b.size;
        if (b.stored[k] == 0) return self.bytes[i];
        return self.load(b, k)[i - k * b.size];
    }

    fn copy(self: Ring, pos: u64, out: []u8) void {
        var done: usize = 0;
        while (done < out.len) {
            const i = self.index(pos + done);
            var source: []const u8 = self.bytes[i..];
            if (self.blocks) |b| {
                const k = i / b.size;
                const block = if (b.stored[k] == 0) self.span(b, k) else self.load(b, k);
                source = block[i - k * b.size ..];
            }
            const n = @min(source.len, out.len - done);
            @memcpy(out[done..][0..n], source[0..n]);
            done += n;
        }
    }

    // The next plain block that the writer has left `lag` bytes behind, or null.
    fn waitingBlock(self: Ring, b: *Blocks) ?usize {
        if (self.end > self.bytes.len and b.sealed < self.end - self.bytes.len) {
            // The writer has come round to these blocks again. Continue at the oldest whole block.
            const oldest = self.end - self.bytes.len;
            const into = self.index(oldest) % b.size;
            b.sealed = oldest + (if (into == 0) 0 else self.span(b, self.index(oldest) / b.size).len - into);
        }
        while (true) {
            const i = self.index(b.sealed);
            const k = i / b.size;
            const stop = b.sealed + (k * b.size + self.span(b, k).len - i);
            if (stop + b.lag > self.end) return null;
            if (b.stored[k] == 0) return k;
            b.sealed = stop;
        }
    }

    /// Starts packing a ring that may already hold rows. Blocks before the oldest row are not
    /// offered: in a ring that has not wrapped, nothing has touched their memory.
    pub fn startPacking(self: *Ring, b: *Blocks) void {
        b.sealed = self.first - self.index(self.first) % b.size;
        self.blocks = b;
    }

    pub fn waiting(self: Ring) bool {
        const b = self.blocks orelse return false;
        return b.packing != null or self.waitingBlock(b) != null;
    }

    pub const Step = enum { nothing, more, done };

    /// Packs one piece of the next waiting block and returns `.more` while that block has pieces
    /// left. The block stays plain, and readable and writable, until its last piece is packed.
    /// A block that does not shrink by an eighth stays plain.
    pub fn packStep(self: Ring) Step {
        const b = self.blocks orelse return .nothing;
        const k = b.packing orelse start: {
            const next = self.waitingBlock(b) orelse return .nothing;
            const length = self.span(b, next).len;
            b.sealed += next * b.size + length - self.index(b.sealed);
            b.reuse(b.scratch.ptr, b.scratch.len);
            b.packing = next;
            b.consumed = 0;
            b.produced = 2 * ((length + b.piece - 1) / b.piece);
            break :start next;
        };
        const block = self.span(b, k);
        const limit = @min(block.len - block.len / 8, b.scratch.len);
        const in = block[b.consumed..@min(b.consumed + b.piece, block.len)];
        const room = @min(limit -| b.produced, std.math.maxInt(u16));
        const n = if (room == 0) 0 else b.pack(b.scratch.ptr + b.produced, room, in.ptr, in.len);
        if (n == 0) {
            self.endPacking(b);
            return .done;
        }
        std.debug.assert(n <= room);
        std.mem.writeInt(u16, b.scratch[2 * (b.consumed / b.piece) ..][0..2], @intCast(n), .little);
        b.produced += n;
        b.consumed += in.len;
        if (b.consumed < block.len) return .more;
        @memcpy(block[0..b.produced], b.scratch[0..b.produced]);
        b.stored[k] = @intCast(b.produced);
        b.release(block.ptr + b.produced, block.len - b.produced);
        self.endPacking(b);
        return .done;
    }

    // The scratch holds nothing the ring needs once a block is installed or given up.
    fn endPacking(self: Ring, b: *Blocks) void {
        _ = self;
        b.packing = null;
        b.release(b.scratch.ptr, b.scratch.len);
    }

    /// Returns the unpacked block that a read left behind.
    pub fn rest(self: Ring) void {
        const b = self.blocks orelse return;
        if (b.cache != .in_use) return;
        b.loaded = null;
        b.release(b.plain.ptr, b.plain.len);
        b.cache = .given_back;
    }

    pub fn makeRoom(self: *Ring, length: usize) void {
        std.debug.assert(length <= self.bytes.len);
        while (self.end - self.first + length > self.bytes.len) {
            while (true) {
                const byte = self.at(self.first);
                self.first += 1;
                if (byte == '\n') break;
            }
        }
    }

    pub fn writeAt(self: Ring, pos: u64, row: []const u8) void {
        var done: usize = 0;
        while (done < row.len) {
            const i = self.index(pos + done);
            var target = self.bytes[i..];
            if (self.blocks) |b| {
                const k = i / b.size;
                const block = self.span(b, k);
                // The pieces packed so far describe bytes that are about to change.
                if (b.packing == k) self.endPacking(b);
                if (b.stored[k] != 0) {
                    // Rows the ring still holds can follow the written bytes in this block.
                    const plain = self.load(b, k);
                    b.reuse(block.ptr + b.stored[k], block.len - b.stored[k]);
                    @memcpy(block, plain);
                    b.stored[k] = 0;
                    b.loaded = null;
                }
                target = block[i - k * b.size ..];
            }
            const n = @min(target.len, row.len - done);
            @memcpy(target[0..n], row[done..][0..n]);
            done += n;
        }
    }

    /// Publishes `length` bytes that writeAt has placed at `end`.
    pub fn commit(self: *Ring, length: usize) void {
        self.end += length;
    }

    pub fn append(self: *Ring, row: []const u8) void {
        std.debug.assert(row.len > 0 and row[row.len - 1] == '\n');
        self.makeRoom(row.len);
        self.writeAt(self.end, row);
        self.commit(row.len);
    }

    // A reflow rewrites the terminal's recent physical rows. Keep the archive
    // preceding that window and move to a disjoint interval of absolute cursors.
    pub fn replaceTail(self: *Ring, rows: usize) void {
        var remaining = rows;
        while (remaining > 0 and self.end > self.first) : (remaining -= 1) {
            self.end -= 1;
            while (self.end > self.first and self.at(self.end - 1) != '\n') self.end -= 1;
        }
        const advance = 2 * self.bytes.len;
        // The reflowed rows land in the block that holds `end`. Offer it again after they pass.
        if (self.blocks) |b| b.sealed = @min(b.sealed, self.end - self.index(self.end) % b.size) + advance;
        self.first += advance;
        self.end += advance;
    }

    pub const Page = struct { count: usize, older: u64 };

    // Prefer complete rows when paging backward within the byte and row limits.
    pub fn page(self: Ring, before: u64, out: []u8, rows: usize) ?Page {
        if (before <= self.first or before > self.end) return null;
        if (before < self.end and self.at(before) & 0xc0 == 0x80) return null;
        var start = before;
        var pos = before;
        var lines: usize = 0;
        while (pos > self.first and before - pos < out.len and lines < rows) {
            pos -= 1;
            if (pos == self.first or self.at(pos - 1) == '\n') {
                start = pos;
                lines += 1;
            }
        }
        // A single row of grapheme clusters can exceed the entire wire page.
        // Continue inside that row only at a UTF-8 scalar boundary.
        if (start == before) {
            while (pos < before and self.at(pos) & 0xc0 == 0x80) pos += 1;
            start = pos;
        }
        const count: usize = @intCast(before - start);
        self.copy(start, out[0..count]);
        return .{ .count = count, .older = if (start > self.first) start else 0 };
    }
};

test "the quiet period starts when the handling of an event ends" {
    var lull = Lull{ .ms = 20 };
    // An event arrives at 1000. Its handling, a resize with a reflow, ends at 1025.
    lull.ready();
    try std.testing.expect(!lull.due(1025));
    lull.settle(1025);
    try std.testing.expectEqual(@as(i64, 20), lull.wait(1025));
    // An empty poll straight after the slow handler has seen no quiet yet.
    try std.testing.expect(!lull.due(1026));
    try std.testing.expect(!lull.due(1044));
    try std.testing.expect(lull.due(1045));
}

test "a poll cut short does not end the quiet period early" {
    var lull = Lull{ .ms = 20 };
    lull.ready();
    lull.settle(1000);
    // The poll returned after 1 ms, for a peer check's deadline. Nothing is packed, and the
    // next poll waits for the rest.
    try std.testing.expect(!lull.due(1001));
    try std.testing.expectEqual(@as(i64, 19), lull.wait(1001));
    // Answering that check is work, so the period starts again.
    lull.busy(1001);
    try std.testing.expect(!lull.due(1020));
    try std.testing.expectEqual(@as(i64, 1), lull.wait(1020));
    try std.testing.expect(lull.due(1021));
    try std.testing.expectEqual(@as(i64, 0), lull.wait(1021));
}

test "the pieces of a block follow each other until something arrives" {
    var lull = Lull{ .ms = 20 };
    lull.ready();
    lull.settle(1000);
    try std.testing.expect(lull.due(1020));
    // A piece is packed and the block has more. The next poll does not wait, and an empty one
    // continues the block.
    lull.packed_at(1021, true);
    try std.testing.expectEqual(@as(i64, 0), lull.wait(1021));
    try std.testing.expect(lull.due(1021));
    // A key arrives instead. It is handled first, and the block continues after a quiet period.
    lull.ready();
    try std.testing.expect(!lull.due(1022));
    lull.settle(1022);
    try std.testing.expectEqual(@as(i64, 20), lull.wait(1022));
    try std.testing.expect(!lull.due(1041));
    try std.testing.expect(lull.due(1042));
    // The last piece ends the block: one block for each quiet period.
    lull.packed_at(1043, false);
    try std.testing.expect(!lull.due(1062));
    try std.testing.expect(lull.due(1063));
}

test "eviction, wraparound, byte and row limits and stable older pages" {
    var buf: [13]u8 = undefined;
    var ring = Ring{ .bytes = &buf };
    for ([_][]const u8{ "ab\n", "cde\n", "fg\n", "hij\n" }) |row| ring.append(row);
    var out: [5]u8 = undefined;
    const newest = ring.page(ring.end, &out, 2).?;
    try std.testing.expectEqualStrings("hij\n", out[0..newest.count]);
    ring.append("k\n");
    const older = ring.page(newest.older, &out, 1).?;
    try std.testing.expectEqualStrings("fg\n", out[0..older.count]);
    try std.testing.expect(older.older != 0);
    ring.append("123456789012\n");
    try std.testing.expect(ring.page(older.older, &out, 1) == null);
}

test "pages can split one long row at scalar boundaries" {
    var storage: [24]u8 = undefined;
    var ring = Ring{ .bytes = &storage };
    ring.append("界界界\n");
    var out: [5]u8 = undefined;
    const newest = ring.page(ring.end, &out, 1).?;
    try std.testing.expectEqualStrings("界\n", out[0..newest.count]);
    const middle = ring.page(newest.older, &out, 1).?;
    try std.testing.expectEqualStrings("界", out[0..middle.count]);
    const oldest = ring.page(middle.older, &out, 1).?;
    try std.testing.expectEqualStrings("界", out[0..oldest.count]);
    try std.testing.expectEqual(@as(u64, 0), oldest.older);
    try std.testing.expect(ring.page(1, &out, 1) == null);
}

// The ring, its unpacked block and its scratch in the tests below, with a flag for every byte
// the ring has given back and not taken into use again.
const ring_room = 331;
const block_room = 32;
var arena: [ring_room + 2 * block_room]u8 = undefined;
var given_back: [arena.len]bool = undefined;

fn givenBack(memory: [*]const u8, n: usize) bool {
    const start = @intFromPtr(memory) - @intFromPtr(&arena);
    return std.mem.findScalar(bool, given_back[start..][0..n], true) != null;
}

fn testBlocks(size: usize, lag: usize, capacity: usize, stored: []u32) Blocks {
    @memset(&given_back, false);
    return .{
        .size = size,
        .piece = size,
        .lag = lag,
        .stored = stored[0 .. (capacity + size - 1) / size],
        .plain = arena[ring_room..][0..size],
        .scratch = arena[ring_room + block_room ..][0..size],
        .pack = run_lengths.pack,
        .unpack = run_lengths.unpack,
        .release = run_lengths.release,
        .reuse = run_lengths.reuse,
    };
}

// No byte that the ring can still read lies in memory it has given back.
fn expectInUse(ring: Ring) !void {
    const b = ring.blocks orelse return;
    for (b.stored, 0..) |length, k| {
        const block = ring.span(b, k);
        try std.testing.expect(!givenBack(block.ptr, if (length == 0) block.len else length));
    }
    if (b.loaded != null) try std.testing.expect(!givenBack(b.plain.ptr, b.plain.len));
    if (b.packing != null) try std.testing.expect(!givenBack(b.scratch.ptr, b.produced));
}

// Run lengths as (count, byte) pairs: small enough to check by hand, and rows without runs do not shrink.
const run_lengths = struct {
    fn pack(out: [*]u8, room: usize, in: [*]const u8, n: usize) callconv(.c) usize {
        if (givenBack(out, room) or givenBack(in, n)) @panic("packing in memory that was given back");
        var used: usize = 0;
        var i: usize = 0;
        while (i < n) {
            var run: usize = 1;
            while (i + run < n and run < 255 and in[i + run] == in[i]) run += 1;
            if (used + 2 > room) return 0;
            out[used] = @intCast(run);
            out[used + 1] = in[i];
            used += 2;
            i += run;
        }
        return used;
    }

    fn unpack(out: [*]u8, n: usize, in: [*]const u8, size: usize) callconv(.c) bool {
        if (givenBack(out, n) or givenBack(in, size)) @panic("unpacking in memory that was given back");
        var written: usize = 0;
        var i: usize = 0;
        while (i + 1 < size) : (i += 2) {
            if (in[i] == 0 or in[i] > n - written) return false;
            @memset(out[written..][0..in[i]], in[i + 1]);
            written += in[i];
        }
        return i == size and written == n;
    }

    // Overwrite what the ring gave back, so that a read of it fails a comparison.
    fn release(memory: [*]u8, n: usize) callconv(.c) void {
        @memset(memory[0..n], 0xa5);
        @memset(given_back[@intFromPtr(memory) - @intFromPtr(&arena) ..][0..n], true);
    }

    fn reuse(memory: [*]u8, n: usize) callconv(.c) void {
        @memset(given_back[@intFromPtr(memory) - @intFromPtr(&arena) ..][0..n], false);
    }
};

fn randomRow(random: std.Random, row: []u8) void {
    var byte: u8 = 'a';
    var i: usize = 0;
    while (i < row.len) : (i += 1) {
        if (random.uintLessThan(u8, 4) == 0) byte = "abc "[random.uintLessThan(usize, 4)];
        row[i] = byte;
        // A two-byte scalar, where a page may not start on the second byte.
        if (i + 1 < row.len and random.uintLessThan(u8, 12) == 0) {
            row[i] = 0xc3;
            row[i + 1] = 0xa9;
            i += 1;
        }
    }
}

test "a packed ring returns the same rows and cursors as a plain ring" {
    var packed_blocks: usize = 0;
    var reads_of_packed_blocks: usize = 0;
    var seed: u64 = 0;
    while (seed < 400) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var plain_bytes: [ring_room]u8 = undefined;
        const capacity = random.intRangeAtMost(usize, 40, ring_room);
        const size = random.intRangeAtMost(usize, 4, block_room);
        var stored: [ring_room / 4 + 1]u32 = @splat(0);
        var blocks = testBlocks(size, random.uintLessThan(usize, 2 * size), capacity, &stored);
        blocks.piece = random.intRangeAtMost(usize, @max(2, size / 3), size);
        var model = Ring{ .bytes = plain_bytes[0..capacity] };
        var ring = Ring{ .bytes = arena[0..capacity] };
        // The keeper starts packing when a session first has a block of rows. One seed in four
        // does that at a later step, and the others before the first row.
        const starts_packing = if (seed % 4 == 3) random.uintLessThan(usize, 200) else 0;
        var older: u64 = 0;
        var row: [330]u8 = undefined;
        var step: usize = 0;
        while (step < 300) : (step += 1) {
            if (step == starts_packing) ring.startPacking(&blocks);
            switch (random.uintLessThan(u8, 15)) {
                0...5 => {
                    const n = random.intRangeAtMost(usize, 1, @min(30, capacity));
                    randomRow(random, row[0 .. n - 1]);
                    row[n - 1] = '\n';
                    model.append(row[0..n]);
                    ring.append(row[0..n]);
                },
                6 => {
                    // A long row arrives in pieces at `end` and may fail before its newline.
                    const n = random.intRangeAtMost(usize, 1, capacity - 1);
                    randomRow(random, row[0..n]);
                    model.makeRoom(n + 1);
                    ring.makeRoom(n + 1);
                    const fails = random.uintLessThan(u8, 4) == 0;
                    const sent = if (fails) random.uintLessThan(usize, n) else n;
                    var written: usize = 0;
                    while (written < sent) {
                        const piece = random.intRangeAtMost(usize, 1, sent - written);
                        model.writeAt(model.end + written, row[written..][0..piece]);
                        ring.writeAt(ring.end + written, row[written..][0..piece]);
                        written += piece;
                    }
                    if (fails) {
                        model.append("!\n");
                        ring.append("!\n");
                    } else {
                        model.writeAt(model.end + n, "\n");
                        ring.writeAt(ring.end + n, "\n");
                        model.commit(n + 1);
                        ring.commit(n + 1);
                    }
                },
                7 => {
                    const rows = random.uintLessThan(usize, 6);
                    model.replaceTail(rows);
                    ring.replaceTail(rows);
                },
                8 => {
                    // A row larger than the budget empties the ring.
                    model.first = model.end;
                    ring.first = ring.end;
                    model.append("-\n");
                    ring.append("-\n");
                },
                // The owner packs when it has time: often one piece, with other work before the
                // next, sometimes everything, sometimes nothing for so long that the writer
                // comes round again.
                9, 10 => _ = ring.packStep(),
                11 => while (ring.waiting()) {
                    _ = ring.packStep();
                },
                else => {
                    const before = switch (random.uintLessThan(u8, 3)) {
                        0 => ring.end,
                        1 => older,
                        else => ring.first + random.uintLessThan(u64, ring.end - ring.first + 3),
                    };
                    var expected: [40]u8 = undefined;
                    var actual: [40]u8 = undefined;
                    const room = random.intRangeAtMost(usize, 1, expected.len);
                    const rows = random.intRangeAtMost(usize, 1, 5);
                    const want = model.page(before, expected[0..room], rows);
                    for (blocks.stored) |length| reads_of_packed_blocks += @intFromBool(length != 0 and want != null);
                    const got = ring.page(before, actual[0..room], rows);
                    try std.testing.expectEqual(want == null, got == null);
                    if (want) |page| {
                        try std.testing.expectEqual(page.older, got.?.older);
                        try std.testing.expectEqualStrings(expected[0..page.count], actual[0..got.?.count]);
                        older = page.older;
                    }
                    if (random.boolean()) ring.rest();
                },
            }
            try std.testing.expectEqual(model.first, ring.first);
            try std.testing.expectEqual(model.end, ring.end);
            try expectInUse(ring);
            for (blocks.stored) |length| packed_blocks += @intFromBool(length != 0);
        }
        // Everything the plain ring still holds, oldest page last.
        var cursor = model.end;
        while (cursor != 0 and model.end > model.first) {
            var expected: [17]u8 = undefined;
            var actual: [17]u8 = undefined;
            const want = model.page(cursor, &expected, 3).?;
            const got = ring.page(cursor, &actual, 3).?;
            try std.testing.expectEqualStrings(expected[0..want.count], actual[0..got.count]);
            try std.testing.expectEqual(want.older, got.older);
            cursor = want.older;
        }
    }
    // The comparison above is empty unless blocks were packed and read back.
    try std.testing.expect(packed_blocks > 2_000 and reads_of_packed_blocks > 200);
}

test "packing that starts late offers only blocks that hold rows" {
    var stored: [4]u32 = @splat(0);
    var blocks = testBlocks(16, 8, 64, &stored);
    var ring = Ring{ .bytes = arena[0..64] };
    ring.append("aaaaaaaaaaaaaaa\n");
    ring.append("bbbbbbbbbbbbbbb\n");
    // A reflow moves every position two rings ahead, and the ring has still not wrapped.
    ring.replaceTail(1);
    ring.append("ccccccccccccccc\n");
    ring.append("ddddddd\n");
    try std.testing.expect(!ring.waiting());
    ring.startPacking(&blocks);
    while (ring.waiting()) _ = ring.packStep();
    try std.testing.expectEqualSlices(u32, &.{ 6, 6, 0, 0 }, &stored);
    try expectInUse(ring);
    var out: [40]u8 = undefined;
    const page = ring.page(ring.end, &out, 3).?;
    try std.testing.expectEqualStrings("aaaaaaaaaaaaaaa\nccccccccccccccc\nddddddd\n", out[0..page.count]);
    try std.testing.expectEqual(@as(u64, 0), page.older);
}

test "a block packs once the writer is a lag past it and unpacks when rows return to it" {
    var stored: [4]u32 = @splat(0);
    var blocks = testBlocks(16, 8, 64, &stored);
    const bytes = arena[0..64];
    var ring = Ring{ .bytes = bytes, .blocks = &blocks };
    ring.append("aaaaaaaaaaaaaaa\n");
    ring.append("bbbbbb\n");
    try std.testing.expect(!ring.waiting());
    ring.append("c\n");
    // Nothing is packed until the owner asks.
    try std.testing.expect(ring.waiting());
    try std.testing.expectEqual(@as(u32, 0), stored[0]);
    try std.testing.expectEqual(Ring.Step.done, ring.packStep());
    try std.testing.expect(!ring.waiting());
    // The length of the one piece and two pairs replace sixteen bytes, and the rest of the
    // block is given back.
    try std.testing.expectEqualSlices(u8, &.{ 4, 0, 15, 'a', 1, '\n' }, bytes[0..6]);
    try std.testing.expect(!givenBack(bytes.ptr, 6) and givenBack(bytes.ptr + 6, 10));
    try std.testing.expectEqual(@as(u32, 6), stored[0]);
    try std.testing.expectEqual(@as(u8, 0xa5), bytes[6]);
    var out: [16]u8 = undefined;
    const oldest = ring.page(16, &out, 1).?;
    try std.testing.expectEqualStrings("aaaaaaaaaaaaaaa\n", out[0..oldest.count]);
    // A reflow that takes back all three rows returns the writer to the first block.
    ring.replaceTail(3);
    ring.append("dd\n");
    try std.testing.expectEqual(@as(u32, 0), stored[0]);
    try std.testing.expectEqualStrings("dd\n", bytes[0..3]);
    try expectInUse(ring);
    // The spare block still holds the copy that the write unpacked from.
    try std.testing.expect(!givenBack(blocks.plain.ptr, blocks.plain.len));
    ring.rest();
    try std.testing.expect(givenBack(blocks.plain.ptr, blocks.plain.len));
    // Rows without runs do not shrink by an eighth and stay plain.
    ring.append("abcabcabcabca\n");
    ring.append("abcabcabcabcabcabcabcabcabcabcab\n");
    while (ring.waiting()) _ = ring.packStep();
    try std.testing.expectEqual(@as(u32, 0), stored[0]);
    try std.testing.expectEqual(@as(u32, 0), stored[1]);
    // The writer passes every block twice before the owner has time. The owner is then offered
    // only blocks that hold what the ring holds now, and never the block the writer is in.
    for (0..9) |_| ring.append("eeeeeeeeeeeeeee\n");
    try std.testing.expectEqual(@as(usize, 2), ring.index(ring.end));
    _ = ring.packStep();
    try std.testing.expectEqualSlices(u32, &.{ 0, 8, 0, 0 }, &stored);
    while (ring.waiting()) _ = ring.packStep();
    try std.testing.expectEqualSlices(u32, &.{ 0, 8, 8, 0 }, &stored);
    try expectInUse(ring);
    var all: [64]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 64), ring.page(ring.end, &all, 4).?.count);
    for (0..4) |i| try std.testing.expectEqualStrings("eeeeeeeeeeeeeee\n", all[16 * i ..][0..16]);
}

test "a block is packed a piece at a time and stays in use meanwhile" {
    var stored: [4]u32 = @splat(0);
    var blocks = testBlocks(16, 8, 64, &stored);
    blocks.piece = 8;
    const bytes = arena[0..64];
    var ring = Ring{ .bytes = bytes, .blocks = &blocks };
    ring.append("aaaaaaaaaaaaaaa\n");
    ring.append("bbbbbbb\n");
    try std.testing.expectEqual(Ring.Step.more, ring.packStep());
    // Half packed: the block is plain, and the owner can read it or handle input.
    try std.testing.expectEqual(@as(u32, 0), stored[0]);
    try expectInUse(ring);
    var out: [16]u8 = undefined;
    try std.testing.expectEqualStrings("aaaaaaaaaaaaaaa\n", out[0..ring.page(16, &out, 1).?.count]);
    try std.testing.expectEqual(Ring.Step.done, ring.packStep());
    // Two lengths, then eight a, then seven a and the newline.
    try std.testing.expectEqualSlices(u8, &.{ 2, 0, 4, 0, 8, 'a', 7, 'a', 1, '\n' }, bytes[0..10]);
    try std.testing.expectEqual(@as(u32, 10), stored[0]);
    try std.testing.expect(givenBack(blocks.scratch.ptr, 16));
    try std.testing.expectEqual(Ring.Step.nothing, ring.packStep());
    try std.testing.expectEqualStrings("aaaaaaaaaaaaaaa\n", out[0..ring.page(16, &out, 1).?.count]);
}

test "rows written into a half-packed block drop its pieces" {
    var stored: [4]u32 = @splat(0);
    var blocks = testBlocks(16, 8, 64, &stored);
    blocks.piece = 8;
    const bytes = arena[0..64];
    var ring = Ring{ .bytes = bytes, .blocks = &blocks };
    ring.append("aaaaaaaaaaaaaaa\n");
    ring.append("bbbbbbb\n");
    try std.testing.expectEqual(Ring.Step.more, ring.packStep());
    // A reflow takes both rows back, and the next row lands in the block being packed.
    ring.replaceTail(2);
    ring.append("zz\n");
    try std.testing.expectEqual(@as(?usize, null), blocks.packing);
    try std.testing.expect(givenBack(blocks.scratch.ptr, 16));
    try std.testing.expectEqual(@as(u32, 0), stored[0]);
    try std.testing.expectEqualStrings("zz\n", bytes[0..3]);
    try std.testing.expectEqual(Ring.Step.nothing, ring.packStep());
    // The block is offered again once the writer has left it behind.
    ring.append("ccccccccccccccc\n");
    ring.append("dddd\n");
    while (ring.waiting()) _ = ring.packStep();
    try std.testing.expect(stored[0] != 0);
    var out: [3]u8 = undefined;
    const oldest = ring.page(ring.first + 3, &out, 1).?;
    try std.testing.expectEqualStrings("zz\n", out[0..oldest.count]);
}
