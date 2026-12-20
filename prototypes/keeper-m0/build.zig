const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const step = b.step("test", "Run keeper unit tests");
    for ([_][]const u8{ "history_ring.zig", "rest.zig", "program_resume.zig", "program_status.zig", "status_text.zig" }) |path| {
        const tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = target,
            .optimize = optimize,
        }) });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    const sim = b.addObject(.{ .name = "keeper-sim", .root_module = b.createModule(.{
        .root_source_file = b.path("sim_keeper.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
        .link_libc = true,
    }) });
    const campaign = b.step("sim", "Run a local seeded keeper simulation");
    for ([_]*std.Build.Step{ step, campaign }, 0..) |sim_step, i| {
        const driver = b.addSystemCommand(&.{"python3"});
        driver.addFileArg(b.path("sim/run.py"));
        driver.addFileArg(sim.getEmittedBin());
        if (i == 0) driver.addArg("--fixed") else driver.addPassthruArgs();
        driver.has_side_effects = true;
        sim_step.dependOn(&driver.step);
    }

    const protocol = b.createModule(.{
        .root_source_file = b.path("protocol_properties.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // Clang's coverage metadata is incompatible with the pinned Darwin fuzz runtime.
    const frame_io = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .fuzz = false });
    frame_io.addCSourceFiles(.{ .files = &.{ "frame_io.c", "testdata/frame_socket.c" } });
    protocol.addObject(b.addObject(.{ .name = "frame-test-io", .root_module = frame_io }));
    const run = b.addRunArtifact(b.addTest(.{ .root_module = protocol }));
    step.dependOn(&run.step);
    const frames = b.addTest(.{ .root_module = protocol, .filters = &.{"valid request headers"} });
    b.step("valid-frames", "Generate valid keeper request headers").dependOn(&b.addRunArtifact(frames).step);
    const reports = b.addTest(.{ .root_module = protocol, .filters = &.{"status records round-trip"} });
    b.step("status-reports", "Generate keeper status reports").dependOn(&b.addRunArtifact(reports).step);

    // Garbage streams into the production frame path (keeper.zig with test doubles for its C
    // calls) and into the OSC 7501/7577 parsers. Failing inputs land in testdata/regressions.
    const stream = b.createModule(.{
        .root_source_file = b.path("stream_properties.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const settings = b.addOptions();
    settings.addOptionPathUntracked("regressions", b.path("testdata/regressions"));
    stream.addOptions("build_options", settings);
    const stream_io = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .fuzz = false });
    stream_io.addCSourceFiles(.{ .files = &.{ "frame_io.c", "testdata/stream_socket.c" } });
    stream.addObject(b.addObject(.{ .name = "stream-test-io", .root_module = stream_io }));
    const streams = [_]struct { []const u8, []const u8, ?[]const u8 }{
        .{ "test", "", null },
        .{ "garbage-frames", "Fuzz the frame path with garbage streams", "garbage frame streams" },
        .{ "garbage-osc", "Fuzz the status parsers with garbage output", "garbage terminal output" },
    };
    for (streams) |entry| {
        const filters: []const []const u8 = if (entry[2]) |filter| &.{filter} else &.{};
        const run_stream = b.addRunArtifact(b.addTest(.{ .root_module = stream, .filters = filters }));
        run_stream.setCwd(b.path(".")); // testdata/regressions is relative to the build root.
        // Never cached: every run replays testdata/regressions, which is not a build input.
        run_stream.has_side_effects = true;
        if (entry[2] == null) step.dependOn(&run_stream.step) else b.step(entry[0], entry[1]).dependOn(&run_stream.step);
    }
}
