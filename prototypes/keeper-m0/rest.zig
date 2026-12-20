//! When the keeper gives the terminal's blank pages back to the system (blank_pages.c).
const std = @import("std");

/// The event loop owes the terminal a visit once it has handled something, and starts it when its
/// polls have found nothing ready for `ms`: between `ms` and twice `ms` after the last event. It
/// reads the clock only when a poll times out, so a handled event costs three assignments.
///
/// A visit is a row of bounded steps. While one is under way the loop polls without waiting, and
/// takes the next step only when that poll finds nothing ready. Anything that arrives is handled
/// first and ends the visit; the next one starts from the beginning after a new rest.
pub const Rest = struct {
    ms: i64,
    owed: bool = false,
    /// When the first poll after the last handled event timed out.
    since: ?i64 = null,
    /// A visit has taken a step and has more to look at.
    visiting: bool = false,

    /// A poll returned an event.
    pub fn handled(self: *Rest) void {
        self.owed = true;
        self.since = null;
        self.visiting = false;
    }

    /// The longest the next poll may wait, given what else limits it. Negative is no limit.
    pub fn limit(self: Rest, delay_ms: c_int) c_int {
        if (self.visiting) return 0;
        if (!self.owed or (delay_ms >= 0 and delay_ms <= self.ms)) return delay_ms;
        return @intCast(self.ms);
    }

    /// A poll timed out at `now`, with no visit under way. Returns whether one is due, and then
    /// owes nothing. Without a clock nothing is due.
    pub fn due(self: *Rest, now: ?i64) bool {
        if (!self.owed) return false;
        const at = now orelse return false;
        const from = self.since orelse {
            self.since = at;
            return false;
        };
        if (at - from < self.ms) return false;
        self.owed = false;
        self.since = null;
        return true;
    }

    /// A step of the visit ended, with or without `more` to look at.
    pub fn stepped(self: *Rest, more: bool) void {
        self.visiting = more;
    }
};

test "the visit comes after a full rest and once per burst" {
    var rest = Rest{ .ms = 1000 };
    try std.testing.expectEqual(@as(c_int, -1), rest.limit(-1));
    try std.testing.expect(!rest.due(5));
    rest.handled();
    try std.testing.expectEqual(@as(c_int, 1000), rest.limit(-1));
    try std.testing.expectEqual(@as(c_int, 1000), rest.limit(5000));
    try std.testing.expectEqual(@as(c_int, 20), rest.limit(20));
    // The first timeout starts the rest, whatever cut the poll short.
    try std.testing.expect(!rest.due(1020));
    try std.testing.expect(!rest.due(null));
    try std.testing.expect(!rest.due(2019));
    try std.testing.expect(rest.due(2020));
    rest.stepped(false);
    try std.testing.expectEqual(@as(c_int, -1), rest.limit(-1));
    try std.testing.expect(!rest.due(9000));
}

test "an event during the rest starts it again" {
    var rest = Rest{ .ms = 1000 };
    rest.handled();
    try std.testing.expect(!rest.due(100));
    try std.testing.expect(!rest.due(900));
    rest.handled();
    // 1,100 is a second after the first timeout, and the event came in between.
    try std.testing.expect(!rest.due(1100));
    try std.testing.expect(!rest.due(2099));
    try std.testing.expect(rest.due(2100));
}

test "the steps of a visit follow each other until something arrives" {
    var rest = Rest{ .ms = 1000 };
    rest.handled();
    try std.testing.expect(!rest.due(0));
    try std.testing.expect(rest.due(1000));
    rest.stepped(true);
    // The loop looks for input without waiting, whatever else it waits for.
    try std.testing.expectEqual(@as(c_int, 0), rest.limit(-1));
    try std.testing.expectEqual(@as(c_int, 0), rest.limit(50));
    try std.testing.expect(rest.visiting);
    rest.stepped(true);
    try std.testing.expectEqual(@as(c_int, 0), rest.limit(-1));
    // A key arrives between two steps. It is handled, and the visit is over.
    rest.handled();
    try std.testing.expect(!rest.visiting);
    try std.testing.expectEqual(@as(c_int, 1000), rest.limit(-1));
    // The next visit waits for a full rest again.
    try std.testing.expect(!rest.due(1500));
    try std.testing.expect(!rest.due(2499));
    try std.testing.expect(rest.due(2500));
    rest.stepped(false);
    try std.testing.expect(!rest.visiting);
    try std.testing.expectEqual(@as(c_int, -1), rest.limit(-1));
}
