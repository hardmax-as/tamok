const std = @import("std");
const status = @import("program_status.zig");
const corpus = @import("testdata/protocol_corpus.zig");
const expect = std.testing.expect;
const expectText = std.testing.expectEqualStrings;

extern fn fixture_read_header(wire: *const [4]u8, split_mask: c_uint, result: *[4]u8) bool;

extern fn fixture_disconnect() bool;

test "a detached viewer leaves its partial snapshot request incomplete" {
    try expect(fixture_disconnect());
}

test "valid request headers survive stream segmentation" {
    try std.testing.fuzz({}, frameExample, .{ .corpus = corpus.frames });
}

fn frameExample(_: void, smith: *std.testing.Smith) !void {
    var choice: [4]u8 = undefined;
    smith.bytes(&choice);
    try checkFrame(choice);
}

fn checkFrame(choice: [4]u8) !void {
    const command = "JSIZ"[choice[0] % 4];
    const argument: u16 = switch (command) {
        'J', 'S' => (choice[0] >> 2) & 1,
        'I' => 1 + std.mem.readInt(u16, choice[2..4], .big) % 8192,
        'Z' => 0,
        else => unreachable,
    };
    var wire = [4]u8{ 1, command, 0, 0 };
    std.mem.writeInt(u16, wire[2..4], argument, .big);
    var got: [4]u8 = undefined;
    try expect(fixture_read_header(&wire, choice[1] & 7, &got));
    try std.testing.expectEqualSlices(u8, &wire, &got);
}

test "status records round-trip and retain their contents after an ignored report" {
    try std.testing.fuzz({}, statusExample, .{ .corpus = corpus.statuses });
}

fn statusExample(_: void, smith: *std.testing.Smith) !void {
    var choice: [4]u8 = undefined;
    smith.bytes(&choice);
    try checkStatus(choice);
}

fn checkStatus(choice: [4]u8) !void {
    const states = [_][]const u8{ "idle", "working", "blocked", "done", "error" };
    const index = choice[0] % states.len;
    const term = if (choice[1] & 1 == 0) "\x07" else "\x1b\\";
    var body_buf: [96]u8 = undefined;
    const body = try std.fmt.bufPrint(&body_buf, "state={s}:id=task-{d}:app=fixture:kind=question:progress={d}", .{
        states[index], choice[3], choice[2] % 101,
    });
    var scanner: status.Scanner = .{};
    var records: status.Records = undefined;
    records.init();
    var wire_buf: [128]u8 = undefined;
    const wire = try std.fmt.bufPrint(&wire_buf, "\x1b]7501;{s}{s}", .{ body, term });
    for (wire[0 .. wire.len - 1]) |b| try expect(scanner.feed(b) == null);
    const report = scanner.feed(wire[wire.len - 1]) orelse return error.MissingReport;
    try expect(report == .report);
    try expectText(body, report.report);
    try expect(records.replace(report.report));

    var percent_buf: [3]u8 = undefined;
    const percent = if (index == 1 or index == 2)
        try std.fmt.bufPrint(&percent_buf, "{d}", .{choice[2] % 101})
    else
        "";
    var expected_buf: [96]u8 = undefined;
    const expected = try std.fmt.bufPrint(&expected_buf, "task-{d}\t{s}\t{s}\t{s}\tfixture\t\t\n", .{
        choice[3], states[index], if (index == 2) @as([]const u8, "question") else "", percent,
    });
    var detail: [status.max_detail_bytes]u8 = undefined;
    try expectText(expected, records.detail(0, &detail));

    const ignored = "\x1b]7501;state=unlisted\x07";
    for (ignored[0 .. ignored.len - 1]) |b| try expect(scanner.feed(b) == null);
    const rejected = scanner.feed(ignored[ignored.len - 1]) orelse return error.MissingReport;
    try expect(rejected == .report and !records.replace(rejected.report));
    // Resume metadata belongs to a different OSC namespace, even on a keeper
    // that also recognizes resume events.
    const resume_body = try std.fmt.bufPrint(&body_buf, "pid={d}:clear=1", .{@as(u16, choice[3]) + 1});
    const resume_wire = try std.fmt.bufPrint(&wire_buf, "\x1b]7577;{s}{s}", .{ resume_body, term });
    for (resume_wire[0 .. resume_wire.len - 1]) |b| try expect(scanner.feed(b) == null);
    const final_event = scanner.feed(resume_wire[resume_wire.len - 1]);
    if (comptime @hasField(status.Event, "program_resume")) {
        const event = final_event orelse return error.MissingResumeEvent;
        try expect(event == .program_resume);
        try expectText(resume_body, event.program_resume);
    } else {
        try expect(final_event == null);
    }
    try std.testing.expectEqual(@as(usize, 1), records.count);
    try expectText(expected, records.detail(0, &detail));
    try expectText("none\n", records.detail(1, &detail));
}

test "fixed seeds exercise both protocol models in normal CI" {
    for ([_]u64{ 165, 7501, 7577 }) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        for (0..64) |sample| {
            var choice: [4]u8 = undefined;
            prng.random().bytes(&choice);
            errdefer std.debug.print("protocol seed {d}, sample {d}, choices {any}\n", .{ seed, sample, choice });
            try checkFrame(choice);
            try checkStatus(choice);
        }
    }
}
