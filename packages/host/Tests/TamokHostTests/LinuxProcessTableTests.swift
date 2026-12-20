#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LinuxProcessTableTests {
  @Test func parsesProcStatWithSpacesParenthesesAndStates() throws {
    let line = "4242 (Web Content (1)) S 100 4242 100 34817 4242 4194304 "
      + "10 0 0 0 120 35 12 8 20 0 4 0 987654 1048576 256 18446744073709551615"
    let parsed = try #require(LinuxProcessTable.parseStat(line))
    #expect(parsed.pid == 4242)
    #expect(parsed.comm == "Web Content (1)")
    #expect(parsed.state == "S")
    #expect(!parsed.isZombie && !parsed.isStopped)
    #expect(parsed.ppid == 100)
    #expect(parsed.pgrp == 4242)
    #expect(parsed.ttyNr == 34817)
    #expect(parsed.tpgid == 4242)
    #expect(parsed.utimeTicks == 120)
    #expect(parsed.stimeTicks == 35)
    #expect(parsed.cutimeTicks == 12)
    #expect(parsed.cstimeTicks == 8)
    #expect(parsed.startTicks == 987_654)
    #expect(parsed.rssPages == 256)

    let zombieLine = "99 (defunct) Z 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 100 0 0"
    let zombie = try #require(LinuxProcessTable.parseStat(zombieLine))
    #expect(zombie.isZombie)
    let stoppedLine = "77 (codex) T 50 77 50 34817 50 0 0 0 0 0 1 2 0 0 20 0 1 0 200 0 10"
    let stopped = try #require(LinuxProcessTable.parseStat(stoppedLine))
    #expect(stopped.isStopped)
    #expect(LinuxProcessTable.parseStat("malformed") == nil)
    #expect(LinuxProcessTable.parseStat("0 (zero) S 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0") == nil)
  }

  @Test func parsesCmdlineStatusUIDAndBootMetadataFromFixtureTree() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let proc = temp.url.appending(path: "proc")
    let pidDir = proc.appending(path: "512")
    let sysKernel = proc.appending(path: "sys/kernel/random")
    let workDir = temp.url.appending(path: "repo")
    let fakeBin = temp.url.appending(path: "bin/codex")
    for dir in [pidDir, sysKernel, workDir, fakeBin.deletingLastPathComponent()] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try Data("stub".utf8).write(to: fakeBin)

    let statText = "512 (codex) S 10 512 10 34817 512 0 0 0 0 0 15 5 0 0 20 0 2 0 5000 0 400\n"
    try Data(statText.utf8).write(to: pidDir.appending(path: "stat"))
    try Data("codex\0--model\0gpt-5\0".utf8).write(to: pidDir.appending(path: "cmdline"))
    try Data("Name:\tcodex\nUid:\t1000\t1000\t1000\t1000\n".utf8).write(to: pidDir.appending(path: "status"))
    try FileManager.default.createSymbolicLink(
      atPath: pidDir.appending(path: "cwd").path, withDestinationPath: workDir.path
    )
    try FileManager.default.createSymbolicLink(
      atPath: pidDir.appending(path: "exe").path, withDestinationPath: fakeBin.path
    )

    try Data("cpu  1 2 3\nbtime 1765000000\n".utf8).write(to: proc.appending(path: "stat"))
    let uuid = "11111111-2222-4333-8444-555555555555"
    try Data("\(uuid)\n".utf8).write(to: sysKernel.appending(path: "boot_id"))
    // Non-numeric / vanished-style directory should be ignored cleanly.
    try FileManager.default.createDirectory(at: proc.appending(path: "self"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: proc.appending(path: "9999"), withIntermediateDirectories: true)

    let entry = try #require(LinuxProcessTable.readEntry(pid: 512, procRoot: proc.path))
    #expect(entry.stat.pid == 512)
    #expect(entry.uid == 1000)
    #expect(entry.cmdline == ["codex", "--model", "gpt-5"])
    #expect(entry.cwd == workDir.path)
    #expect(entry.executable == fakeBin.path)
    #expect(Array(LinuxProcessTable.scanStats(procRoot: proc.path).keys) == [512])
    #expect(LinuxProcessTable.bootTimeSeconds(procRoot: proc.path) == 1_765_000_000)
    #expect(LinuxProcessTable.bootID(procRoot: proc.path) == uuid.uppercased())
  }

  @Test func verifiesLoopbackTCPSocketsFromProcNetFixtures() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let proc = temp.url.appending(path: "proc")
    let fdDir = proc.appending(path: "512/fd")
    let netDir = proc.appending(path: "net")
    for dir in [fdDir, netDir] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(
      atPath: fdDir.appending(path: "3").path, withDestinationPath: "socket:[998877]"
    )
    try FileManager.default.createSymbolicLink(
      atPath: fdDir.appending(path: "4").path, withDestinationPath: "socket:[998878]"
    )
    let tcpTable = """
      sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
       0: 0100007F:1F90 0100007F:C350 01 00000000:00000000 00:00000000 00000000  1000        0 998877 1 0
       1: 0100007F:1F91 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 998878 1 0
    """
    try Data(tcpTable.utf8).write(to: netDir.appending(path: "tcp"))
    #expect(LinuxProcessTable.ownsLoopbackTCPSocket(
      pid: 512, port: 0x1F90, clientPort: 0xC350, ipv6: false, procRoot: proc.path
    ))
    #expect(!LinuxProcessTable.ownsLoopbackTCPSocket(
      pid: 512, port: 0x1F90, clientPort: 0xC351, ipv6: false, procRoot: proc.path
    ))
    #expect(LinuxProcessTable.listeningLoopbackIPv4Ports(pid: 512, procRoot: proc.path) == [0x1F91])
  }

  @Test func readsLinuxPowerSupplyFixturesForBatteryAndDesktop() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let root = temp.url.appending(path: "power_supply")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    #expect(LinuxPowerSupply.read(root: root.path) == nil)

    // Desktop / VM with AC online and no battery.
    let ac = root.appending(path: "AC")
    try FileManager.default.createDirectory(at: ac, withIntermediateDirectories: true)
    try Data("Mains\n".utf8).write(to: ac.appending(path: "type"))
    try Data("1\n".utf8).write(to: ac.appending(path: "online"))
    #expect(LinuxPowerSupply.read(root: root.path) == HostPower(onACPower: true, batteryPercent: nil, charging: nil))

    // Laptop charging on AC.
    let bat = root.appending(path: "BAT0")
    try FileManager.default.createDirectory(at: bat, withIntermediateDirectories: true)
    try Data("Battery\n".utf8).write(to: bat.appending(path: "type"))
    try Data("82\n".utf8).write(to: bat.appending(path: "capacity"))
    try Data("Charging\n".utf8).write(to: bat.appending(path: "status"))
    #expect(LinuxPowerSupply.read(root: root.path) == HostPower(onACPower: true, batteryPercent: 82, charging: true))

    // Laptop discharging on battery.
    try Data("0\n".utf8).write(to: ac.appending(path: "online"))
    try Data("Discharging\n".utf8).write(to: bat.appending(path: "status"))
    try Data("47\n".utf8).write(to: bat.appending(path: "capacity"))
    let discharging = HostPower(onACPower: false, batteryPercent: 47, charging: false)
    #expect(LinuxPowerSupply.read(root: root.path) == discharging)
  }

  @Test func peerCredentialsAndHookTrustVerifySameProcessOverUnixSocket() throws {
    var fds: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &fds) == 0)
    defer {
      PlatformC.close(fds[0])
      PlatformC.close(fds[1])
    }
    let creds = try #require(PlatformSocket.peerCredentials(fds[0]))
    #expect(creds.pid == getpid())
    #expect(creds.uid == geteuid())
    #expect(HookSocket.trustedPeer(fds[0]))
  }

  @Test func openNoFollowAnyRejectsIntermediateAndTrailingSymlinks() throws {
    let rawRoot = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: rawRoot) }
    let rootPath = try #require(FileAccessPolicy.realPath(rawRoot.path))
    let root = URL(fileURLWithPath: rootPath, isDirectory: true)
    let realSub = root.appending(path: "real/sub", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: realSub, withIntermediateDirectories: true)
    let targetFile = realSub.appending(path: "note.txt")
    try Data("hello".utf8).write(to: targetFile)
    try FileManager.default.createSymbolicLink(atPath: root.appending(path: "hop").path, withDestinationPath: "real")
    try FileManager.default.createSymbolicLink(
      atPath: realSub.appending(path: "leaf.txt").path, withDestinationPath: "note.txt"
    )

    // Real multi-component path succeeds.
    let okFD = PlatformFile.openNoFollowAnyWalk(targetFile.path, flags: O_RDONLY | O_CLOEXEC)
    #expect(okFD >= 0)
    if okFD >= 0 {
      _ = PlatformC.close(okFD)
    }

    // Intermediate symlink component fails closed on both absolute and relative openat walks.
    let viaHop = root.appending(path: "hop/sub/note.txt").path
    #expect(PlatformFile.openNoFollowAnyWalk(viaHop, flags: O_RDONLY | O_CLOEXEC) < 0)
    #expect(PlatformFile.openNoFollowAny(viaHop, flags: O_RDONLY | O_CLOEXEC) < 0)
    #expect(PlatformFile.openNoFollowAnyWalk(realSub.appending(path: "leaf.txt").path, flags: O_RDONLY | O_CLOEXEC) < 0)

    let rootFD = PlatformC.open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    try #require(rootFD >= 0)
    defer { _ = PlatformC.close(rootFD) }
    #expect(PlatformFile.openNoFollowAnyWalk("hop/sub/note.txt", at: rootFD, flags: O_RDONLY | O_CLOEXEC) < 0)
    let relOK = PlatformFile.openNoFollowAnyWalk("real/sub/../sub/note.txt", at: rootFD, flags: O_RDONLY | O_CLOEXEC)
    #expect(relOK >= 0)
    if relOK >= 0 {
      _ = PlatformC.close(relOK)
    }

    // PreviewFile rejects a path whose intermediate parent directory is a symlink.
    #expect(throws: WireError.self) {
      _ = try PreviewFile(path: viaHop, requiresOwnedFile: true)
    }

    // RepositoryAttachmentFolder rejects a .git gitfile whose gitdir traverses an intermediate symlink.
    let wt = root.appending(path: "worktree", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    let realGitDir = root.appending(path: "real/gitdir", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: realGitDir, withIntermediateDirectories: true)
    try Data("gitdir: ../hop/gitdir\n".utf8).write(to: wt.appending(path: ".git"))
    #expect(throws: WireError.self) {
      let opened = try RepositoryAttachmentFolder.open(wt.path)
      _ = PlatformC.close(opened.fd)
    }
    try Data("gitdir: ../real/gitdir\n".utf8).write(to: wt.appending(path: ".git"))
    let validRepo = try RepositoryAttachmentFolder.open(wt.path)
    _ = PlatformC.close(validRepo.fd)
  }

  @Test func closedSocketAndPipeWritesDoNotTriggerSigpipe() throws {
    var fds: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &fds) == 0)
    try #require(PlatformSocket.disableSigpipe(fds[0]))
    _ = PlatformC.close(fds[1])
    defer { _ = PlatformC.close(fds[0]) }
    let payload = Data("ping".utf8)
    let sent = payload.withUnsafeBytes { PlatformSocket.sendNoSignal(fds[0], $0.baseAddress, $0.count) }
    #expect(sent < 0)

    let pipe = Pipe()
    try pipe.fileHandleForReading.close()
    let wrote = StdinWriter.write(
      Data(repeating: 0x41, count: 128), to: pipe.fileHandleForWriting, until: .now + .seconds(1)
    )
    #expect(wrote)
  }

  @Test func parseStatRejectsTruncatedAndMalformedLines() {
    #expect(LinuxProcessTable.parseStat("123 (foo)") == nil)
    #expect(LinuxProcessTable.parseStat("123 (foo)X") == nil)
    #expect(LinuxProcessTable.parseStat("123 (foo) ") == nil)
  }
}
