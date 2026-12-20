import AppKit
import Darwin
import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct Workspace019PolishTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func geminiTimeoutDefaultAndClaudeStaleLastKnownUsage() throws {
    #expect(LocalUsageMetricsReader.Configuration().geminiTimeout == .seconds(25))

    let now = Self.now
    let futureReset = now.addingTimeInterval(4 * 3600)
    let staleFetchedMs = Int64(now.addingTimeInterval(-7200).timeIntervalSince1970 * 1000)
    let iso = ISO8601DateFormatter()

    let staleLimitsJSON = """
    {
      "cachedUsageUtilization": {
        "fetchedAtMs": \(staleFetchedMs),
        "utilization": {
          "limits": [
            {"kind":"session_all","group":"session","percent":42.0,"resets_at":"\(iso.string(from: futureReset))"}
          ]
        }
      }
    }
    """
    let staleWindows = LocalUsageMetricsReader.parseClaudeWindows(Data(staleLimitsJSON.utf8), now: now)
    let staleWindow = try #require(staleWindows.first)
    #expect(staleWindow.percentUsed == nil)
    #expect(staleWindow.lastKnownPercent == 42.0)

    let staleUsage = WorkspaceUsage(limits: UsageLimits(windows: staleWindows, asOf: now), now: now)
    #expect(staleUsage.providers.map(\.provider.name) == ["Claude"])
    #expect(staleUsage.providers.first?.value(locale: Locale(identifier: "en_US")) == "Last 42%")
    #expect(staleUsage.providerSections.map(\.provider.name) == ["Claude"])
  }

  @Test func claudeFallbackKeysAndPopoverVisibilityForResetAndUnknown() {
    let now = Self.now
    let futureReset = now.addingTimeInterval(4 * 3600)
    let freshFetchedMs = Int64(now.addingTimeInterval(-120).timeIntervalSince1970 * 1000)
    let iso = ISO8601DateFormatter()

    let fallbackJSON = """
    {
      "cachedUsageUtilization": {
        "fetchedAtMs": \(freshFetchedMs),
        "utilization": {
          "limits": [],
          "five_hour": {"utilization_precise": 18.5, "resets_at": "\(iso.string(from: futureReset))"},
          "seven_day": {"utilization": 64, "resets_at": "\(iso.string(from: futureReset))"},
          "seven_day_opus": {"utilization": 12, "resets_at": "\(iso.string(from: futureReset))"},
          "seven_day_sonnet": {"utilization_precise": 33.2, "resets_at": "\(iso.string(from: futureReset))"},
          "seven_day_codename_secret": {"utilization": 99, "resets_at": "\(iso.string(from: futureReset))"}
        }
      }
    }
    """
    let fallbackWindows = LocalUsageMetricsReader.parseClaudeWindows(Data(fallbackJSON.utf8), now: now)
    #expect(fallbackWindows.map(\.id) == [
      "claude:five_hour", "claude:seven_day", "claude:seven_day_opus", "claude:seven_day_sonnet",
    ])
    #expect(fallbackWindows[0].windowMinutes == 300 && fallbackWindows[0].percentUsed == 18.5)
    #expect(fallbackWindows[1].windowMinutes == 10080 && fallbackWindows[1].percentUsed == 64)
    #expect(fallbackWindows[2].model == "Opus" && fallbackWindows[2].percentUsed == 12)
    #expect(fallbackWindows[3].model == "Sonnet" && fallbackWindows[3].percentUsed == 33.2)

    let resetWindow = UsageWindow(
      id: "claude:session_all", agent: "claude", windowMinutes: 300,
      percentUsed: nil, resetsAt: now.addingTimeInterval(-300), capturedAt: now.addingTimeInterval(-3600)
    )
    let unknownWindow = UsageWindow(
      id: "claude:unknown", agent: "claude", windowMinutes: nil, percentUsed: nil, resetsAt: nil
    )
    let resetUsage = WorkspaceUsage(limits: UsageLimits(windows: [resetWindow], asOf: now), now: now)
    #expect(resetUsage.providers.isEmpty && resetUsage.providerSections.map(\.provider.name) == ["Claude"])
    #expect(resetUsage.providerSections.first?.windows.first?.popoverSubtitle(from: now).hasPrefix("Reset ") == true)

    let unknownUsage = WorkspaceUsage(limits: UsageLimits(windows: [unknownWindow], asOf: now), now: now)
    #expect(unknownUsage.providerSections.map(\.provider.name) == ["Claude"])
    #expect(
      unknownUsage.providerSections.first?.windows.first?.popoverSubtitle(from: now)
        == "No live reading — run /usage in Claude Code"
    )
  }

  @Test func quickAgentLaunchersViewMountsAndTriggersCatalogDiscoveryAutomatically() async throws {
    _ = NSApplication.shared
    let domain = "tamok.test.quick-agent-view." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-agents-view-" + String(UUID().uuidString.prefix(8)))
    let binDir = root.appending(path: "bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "claude"))
    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "agy"))

    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"],
      zmxCandidates: [], agentDirectories: [binDir.path], bundledHost: nil
    )
    let workspace = Workspace(defaults: defaults, local: local)
    let catalog = QuickAgentCatalog()
    let settings = ToolbarCustomizationSettings(defaults: defaults)

    let hostView = NSHostingView(
      rootView: FocusedQuickAgentLaunchers(workspace: workspace, catalog: catalog, settings: settings)
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 220, height: 44),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    window.contentView = hostView
    hostView.layoutSubtreeIfNeeded()
    defer { window.orderOut(nil) }

    let deadline = ContinuousClock.now + .seconds(5)
    while catalog.installed.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(catalog.installed.map(\.kind) == [.claude, .gemini])
  }

  @Test func rostaOnlyWorkspaceReportsRunningAgentsForWorktreeAndCollapsedRepo() async throws {
    let domain = "test-rosta-agents-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/rosta-agents-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    let binDir = root.appending(path: ".local/bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    for name in ["tamok-keeper", "rosta"] {
      try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: name))
    }

    let repo = root.appending(path: "repo").path
    let worktree = root.appending(path: "repo-wt").path
    let sockFile = root.appending(path: "keeper.v1").path
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(fd >= 0)
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: sockFile.utf8) }
    _ = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    let dummySocket = try #require(SocketIdentity(sockFile))
    let claudeShell = LocalShell(id: UUID(), folder: repo, socket: dummySocket, agent: .claude, backend: .rosta)
    let codexShell = LocalShell(id: UUID(), folder: repo, socket: dummySocket, agent: .codex, backend: .rosta)
    let liveShell = LocalShell(id: UUID(), folder: worktree, socket: dummySocket, backend: .rosta)
    try defaults.set(JSONEncoder().encode([claudeShell, codexShell, liveShell]), forKey: "local.sessions")

    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: ["TAMOK_DATA_DIR": root.path],
      zmxCandidates: [], bundledHost: nil
    )
    await local.refresh()
    #expect(local.backend == nil && local.rosta != nil && local.canStart)

    let owner = UUID()
    defer { LocalLiveAgents.shared.set(nil, for: liveShell.id, owner: owner) }
    LocalLiveAgents.shared.set(.gemini, for: liveShell.id, owner: owner)

    let workspace = Workspace(defaults: defaults, local: local)
    #expect(workspace.runningAgents(in: repo) == [.claude, .codex])
    #expect(workspace.runningAgents(in: [repo, worktree]) == [.claude, .codex, .gemini])
  }

  @Test func rostaRootResolvesControllingTTYChildViaDarwinSyscallsWithoutSubprocesses() async throws {
    let root = URL(filePath: "/private/tmp/rosta-tty-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let socketPath = root.appending(path: "keeper.v1").path
    let pidFile = root.appending(path: "child.pid").path
    let helper = try launchFakeKeeperWithTTYChild(socketPath: socketPath, pidFile: pidFile)
    defer { terminateFakeKeeper(helper, pidFile: pidFile) }

    let (identity, childPID) = try await waitForFakeKeeper(socketPath: socketPath, pidFile: pidFile)
    let resolved = try #require(LocalTitleProcess.rostaRoot(socketPath: socketPath, expectedIdentity: identity))
    #expect(resolved.pid == childPID)
    let foreground = try #require(resolved.foreground())
    #expect(foreground.pid == childPID)
  }

  private func writeExecutable(_ content: String, to url: URL) throws {
    try Data(content.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  }

  private func launchFakeKeeperWithTTYChild(socketPath: String, pidFile: String) throws -> Process {
    let script = """
    import fcntl, os, pty, socket, sys, termios, time
    master, slave = pty.openpty()
    r, w = os.pipe()
    child = os.fork()
    if child == 0:
        os.close(master); os.close(r)
        os.setsid()
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        os.dup2(slave, 0); os.dup2(slave, 1); os.dup2(slave, 2)
        if slave > 2: os.close(slave)
        os.write(w, b"ok"); os.close(w)
        time.sleep(15)
        os._exit(0)
    os.close(slave); os.close(w)
    os.read(r, 2); os.close(r)
    with open(sys.argv[2], "w") as f: f.write(str(child))
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(sys.argv[1])
    os.chmod(sys.argv[1], 0o600)
    srv.listen(4)
    time.sleep(15)
    """
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    helper.arguments = ["-c", script, socketPath, pidFile]
    helper.standardInput = FileHandle.nullDevice
    helper.standardOutput = FileHandle.nullDevice
    helper.standardError = FileHandle.nullDevice
    try helper.run()
    return helper
  }

  private func waitForFakeKeeper(socketPath: String, pidFile: String) async throws -> (SocketIdentity, Int32) {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
      if let identity = SocketIdentity(socketPath),
         let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
         let childPID = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
      {
        return (identity, childPID)
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw CocoaError(.fileReadUnknown)
  }

  private func terminateFakeKeeper(_ helper: Process, pidFile: String) {
    if let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
       let childPID = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      kill(childPID, SIGKILL)
    }
    if helper.isRunning {
      helper.terminate()
      helper.waitUntilExit()
    }
  }
}
