#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import Testing

/// Live end-to-end tests exercising the full `rosta` CLI against a real `tamok-keeper` / `zig-keeper` process.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct RostaEndToEndTests {
  private static func keeperBinary() -> String? {
    let env = ProcessInfo.processInfo.environment
    if let explicit = env["TAMOK_TEST_KEEPER"], RostaCreate.isExecutableRegularFile(explicit) {
      return explicit
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    return [
      home.appendingPathComponent("Library/Caches/tamok/keeper-toolchain/zig-keeper").path,
      home.appendingPathComponent(".local/bin/tamok-keeper").path,
    ].first(where: RostaCreate.isExecutableRegularFile)
  }

  private func makeTempRoot(_ prefix: String) throws -> String {
    let raw = "/tmp/\(prefix)-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(
      atPath: raw, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    return try #require(RostaCreate.realpathString(raw))
  }

  private func startShellKeeper(
    binary: String, sessionsDir: String, name: String, cwd: String
  ) async throws -> Process {
    let sessionDir = sessionsDir + "/" + name
    try FileManager.default.createDirectory(
      atPath: sessionDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    let meta = RostaMetadata.SessionMeta(
      cwd: cwd, shell: "/bin/bash", createdAt: "2026-12-10T00:00:00Z", command: nil
    )
    try RostaMetadata.writePrivateJSON(meta, in: sessionDir, file: "meta.json")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.currentDirectoryURL = URL(fileURLWithPath: sessionDir, isDirectory: true)
    process.arguments = ["--shell"]
    process.environment = [:]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let socketPath = sessionDir + "/keeper.v1"
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
      if !RostaCreate.isAbandonedSocket(socketPath) {
        return process
      }
      try await Task.sleep(for: .milliseconds(15))
    }
    process.terminate()
    throw RostaError("Test keeper never published its socket.")
  }

  private func runCLI(
    _ args: [String], env: [String: String], stdin: Data = Data(), isTTY: Bool = true
  ) async -> (Int32, TestRostaIO) {
    let cap = TestRostaIO(stdin: stdin, isTTY: isTTY)
    let code = await RostaCommandLine.run(args, environment: env, executable: nil, io: cap.io)
    return (code, cap)
  }

  @Test func newListLabelsEnvWriteHistoryAndKillEndToEnd() async throws {
    guard let keeper = Self.keeperBinary() else { return }
    let root = try makeTempRoot("rosta-e2e-new")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let sessionsDir = root + "/sessions"
    let workDir = root + "/work"
    try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
    let env: [String: String] = [
      "TAMOK_KEEPER_DIRECTORY": sessionsDir, "TAMOK_KEEPER_EXECUTABLE": keeper,
      "PATH": "/usr/bin:/bin", "ROSTA_TRACK_ENV": "MY_CUSTOM_FLAG", "MY_CUSTOM_FLAG": "hello 'quoted'",
    ]

    let (createCode, createCap) = await runCLI(
      ["new", "alpha.1", "--cwd", workDir, "--labels", "role=worker env=test", "--", "sleep", "30"], env: env
    )
    #expect(createCode == 0 && createCap.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "alpha.1")
    let (dupCode, dupCap) = await runCLI(["new", "alpha.1", "--cwd", workDir], env: env)
    #expect(dupCode == 1 && dupCap.stderr.contains("already exists"))

    try await verifyListAndMetadata(env: env, workDir: workDir)
    try await verifyWriteScreenAndKill(env: env, sessionsDir: sessionsDir, workDir: workDir)
  }

  private func verifyListAndMetadata(env: [String: String], workDir: String) async throws {
    let (lsCode, lsCap) = await runCLI(["ls"], env: env)
    #expect(lsCode == 0 && lsCap.stdout.contains("SESSION\tTITLE\tAGENT\tSTATE\tLABELS"))
    #expect(lsCap.stdout.contains("env=test role=worker"))
    let (shortCode, shortCap) = await runCLI(["ls", "--short"], env: env)
    #expect(shortCode == 0 && shortCap.stdout == "alpha.1\n")

    let (jsonCode, jsonCap) = await runCLI(["ls", "--json"], env: env)
    #expect(jsonCode == 0)
    let entries = try JSONDecoder().decode([RostaListEntry].self, from: jsonCap.stdoutData)
    #expect(entries.count == 1 && entries[0].id == "alpha.1" && entries[0].cwd == workDir)
    #expect(entries[0].pid != nil && entries[0].labels == ["role": "worker", "env": "test"] && entries[0].hasHistory)

    let dotEnv = env.merging(["ROSTA_SESSION": "alpha.1"]) { _, new in new }
    let (g1, g1Cap) = await runCLI(["get", ".", "role"], env: dotEnv)
    #expect(g1 == 0 && g1Cap.stdout == "worker\n")
    #expect(await runCLI(["set", ".", "role=", "stage=beta"], env: dotEnv).0 == 0)
    #expect(await runCLI(["get", ".", "role"], env: dotEnv).0 == 1)
    let (gAll, gAllCap) = await runCLI(["get", "."], env: dotEnv)
    #expect(gAll == 0 && gAllCap.stdout == "env=test\nstage=beta\n")
    #expect(await runCLI(["clear", "."], env: dotEnv).0 == 0)
    #expect(await runCLI(["get", "."], env: dotEnv).1.stdout.isEmpty)

    let (envCode, envCap) = await runCLI(["print-env", "--shell", ".", "MY_CUSTOM_FLAG"], env: dotEnv)
    #expect(envCode == 0 && envCap.stdout == "export MY_CUSTOM_FLAG='hello '\\''quoted'\\'''\n")
  }

  private func verifyWriteScreenAndKill(
    env: [String: String], sessionsDir: String, workDir: String
  ) async throws {
    let writeResult = await runCLI(
      ["write", "alpha.1", "note.txt"], env: env, stdin: Data("written-via-rosta\n".utf8), isTTY: false
    )
    #expect(writeResult.0 == 0)
    #expect(try String(contentsOfFile: workDir + "/note.txt", encoding: .utf8) == "written-via-rosta\n")

    try FileManager.default.createSymbolicLink(
      atPath: workDir + "/sym.txt", withDestinationPath: workDir + "/note.txt"
    )
    #expect(await runCLI(["write", "alpha.1", "sym.txt"], env: env, stdin: Data("no".utf8), isTTY: false).0 == 1)

    let (htmlCode, htmlCap) = await runCLI(["history", "alpha.1", "--screen", "--html"], env: env)
    #expect(htmlCode == 0 && htmlCap.stdout.hasPrefix("<pre class=\"rosta-history\">"))

    #expect(await runCLI(["kill", "alpha.1"], env: env).0 == 0)
    #expect(!FileManager.default.fileExists(atPath: sessionsDir + "/alpha.1"))

    // Abandoned dead directory is cleaned up automatically by `new`.
    let abandoned = sessionsDir + "/stale"
    try FileManager.default.createDirectory(
      atPath: abandoned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    try Data("old".utf8).write(to: URL(fileURLWithPath: abandoned + "/labels.json"))
    #expect(await runCLI(["new", "stale", "--cwd", workDir, "--", "sleep", "30"], env: env).0 == 0)
    _ = await runCLI(["kill", "stale", "--force"], env: env)
  }

  @Test func sendRunWaitPrintTailHistoryAndDetachEndToEnd() async throws {
    guard let keeper = Self.keeperBinary() else { return }
    let root = try makeTempRoot("rosta-e2e-io")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let sessionsDir = root + "/sessions"
    let workDir = root + "/work"
    try FileManager.default.createDirectory(
      atPath: sessionsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
    let procA = try await startShellKeeper(binary: keeper, sessionsDir: sessionsDir, name: "one", cwd: workDir)
    let procB = try await startShellKeeper(binary: keeper, sessionsDir: sessionsDir, name: "two", cwd: workDir)
    defer {
      if procA.isRunning {
        procA.terminate()
      }
      if procB.isRunning {
        procB.terminate()
      }
    }
    let env = ["TAMOK_KEEPER_DIRECTORY": sessionsDir]
    try await Task.sleep(for: .milliseconds(150))

    try await verifySendRunAndWait(env: env, workDir: workDir)
    try await verifyPrintTailDetachAndScrollback(env: env, sessionsDir: sessionsDir, procA: procA)
    #expect(await runCLI(["kill", "one", "two"], env: env).0 == 0)
  }

  private func verifySendRunAndWait(env: [String: String], workDir: String) async throws {
    #expect(await runCLI(["send", "one", "printf 'RAW_SEND_OK' > \(workDir)/sent.txt"], env: env).0 == 0)
    try await Task.sleep(for: .milliseconds(80))
    #expect(!FileManager.default.fileExists(atPath: workDir + "/sent.txt"))

    #expect(await runCLI(["send", "one"], env: env, stdin: Data("\r".utf8), isTTY: false).0 == 0)
    let deadline = ContinuousClock.now + .seconds(5)
    while (try? String(contentsOfFile: workDir + "/sent.txt", encoding: .utf8)) != "RAW_SEND_OK",
          ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(try String(contentsOfFile: workDir + "/sent.txt", encoding: .utf8) == "RAW_SEND_OK")

    #expect(await runCLI(["run", "one", "echo RUN_OK_1 > \(workDir)/run1.txt"], env: env).0 == 0)
    #expect(try String(contentsOfFile: workDir + "/run1.txt", encoding: .utf8).contains("RUN_OK_1"))
    #expect(await runCLI(["run", "one", "exit 42"], env: env).0 == 42)

    #expect(await runCLI(["run", "-d", "one", "sleep 0.1; exit 0"], env: env).0 == 0)
    #expect(await runCLI(["run", "-d", "two", "sleep 0.15; exit 19"], env: env).0 == 0)
    #expect(await runCLI(["wait", "one", "two"], env: env).0 == 19)
  }

  private func verifyPrintTailDetachAndScrollback(
    env: [String: String], sessionsDir: String, procA: Process
  ) async throws {
    #expect(await runCLI(["print", "one", "\r\nROSTA_BANNER_99\r\n"], env: env).0 == 0)
    let (screenCode, screenCap) = await runCLI(["history", "--screen", "one"], env: env)
    #expect(screenCode == 0 && screenCap.stdout.contains("ROSTA_BANNER_99") && !screenCap.stdout.contains("\u{1B}["))
    let (vtCode, vtCap) = await runCLI(["history", "--screen", "--vt", "one"], env: env)
    #expect(vtCode == 0 && vtCap.stdout.contains("ROSTA_BANNER_99"))

    let tailCap = TestRostaIO()
    let tailTask = Task { await RostaCommandLine.run(
      ["tail", "one", "two"],
      environment: env,
      executable: nil,
      io: tailCap.io
    ) }
    try await Task.sleep(for: .milliseconds(100))
    _ = await runCLI(["send", "one", "echo TAIL_ALPHA\r"], env: env)
    _ = await runCLI(["send", "two", "echo TAIL_BETA\r"], env: env)
    let deadline = ContinuousClock.now + .seconds(5)
    while !(tailCap.stdout.contains("[one]") && tailCap.stdout.contains("TAIL_ALPHA")
      && tailCap.stdout.contains("[two]") && tailCap.stdout.contains("TAIL_BETA")),
      ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(25))
    }
    tailTask.cancel()
    _ = await tailTask.value
    #expect(tailCap.stdout.contains("[one]") && tailCap.stdout.contains("TAIL_ALPHA"))
    #expect(tailCap.stdout.contains("[two]") && tailCap.stdout.contains("TAIL_BETA"))

    let directory = KeeperDirectory(path: sessionsDir)
    let ep = try #require(directory.endpoints()["one"])
    let peer1 = try #require(await RostaSession.open(ep, name: "one", directory: directory)?.peer)
    let attached = try #require(directory.connect(
      ep,
      name: "one",
      request: .localAttach(columns: 80, rows: 24, peer: peer1)
    ))
    defer { try? attached.close() }
    #expect(await KeeperInput.receipt(attached) == [1, 0x47, 0, 0])

    #expect(await runCLI(["detach", "one"], env: env).0 == 0 && procA.isRunning)
    let peer2 = try #require(await RostaSession.open(ep, name: "one", directory: directory)?.peer)
    let reattached = try #require(directory.connect(
      ep,
      name: "one",
      request: .localAttach(columns: 80, rows: 24, peer: peer2)
    ))
    defer { try? reattached.close() }
    #expect(await KeeperInput.receipt(reattached) == [1, 0x47, 0, 0])

    _ = await runCLI(["run", "one", "for i in $(seq 1 60); do echo SCROLL_$i; done"], env: env)
    let (scrollCode, scrollCap) = await runCLI(["history", "--scrollback", "5", "one"], env: env)
    #expect(scrollCode == 0 && scrollCap.stdout.contains("SCROLL_60"))
  }
}
