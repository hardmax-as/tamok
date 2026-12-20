import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// End-to-end authenticated HTTP route tests for `/v1/handoff/export` and `/v1/handoff/import`.
@Suite(.timeLimit(.minutes(5)))
struct SessionHandoffHTTPTests {
  private struct RunningHost {
    let baseURL: URL
    let token: String
    let task: Task<Void, Never>
  }

  @Test func httpRoutesAuthenticateAndRoundTripHandoffBetweenTwoHostServers() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    try await HandoffTestFixture.runGit(["switch", "-q", "-c", "feat/http-handoff"], in: pair.sourceRepo)
    try await HandoffTestFixture.commitFile(
      "http.txt", content: "http handoff payload\n", message: "feat: http handoff", in: pair.sourceRepo
    )
    try Data("initial readme\nhttp uncommitted\n".utf8).write(to: pair.sourceRepo.appending(path: "README.md"))

    let sourceEnv = try await startHostServer(
      dataDir: pair.root.appending(path: "source-host"), repoRoot: pair.sourceRepo.path, name: "Source Mac"
    )
    let destEnv = try await startHostServer(
      dataDir: pair.root.appending(path: "dest-host"), repoRoot: pair.destinationRepo.path, name: "Dest Linux"
    )
    defer {
      sourceEnv.task.cancel()
      destEnv.task.cancel()
    }

    try await assertAuthGuards(host: sourceEnv, worktreePath: pair.sourceRepo.path)

    let exported: HandoffExportResponse = try await postJSON(
      to: sourceEnv.baseURL.appending(path: "v1/handoff/export"),
      token: sourceEnv.token,
      body: HandoffExportRequest(worktreePath: pair.sourceRepo.path, note: "Continue on destination")
    )
    let imported: HandoffImportResponse = try await postJSON(
      to: destEnv.baseURL.appending(path: "v1/handoff/import"),
      token: destEnv.token,
      body: HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: exported)
    )

    #expect(imported.appliedPatch && imported.branch.hasPrefix("handoff/feat-http-handoff-"))
    let worktreeURL = URL(fileURLWithPath: imported.worktreePath)
    #expect(try String(contentsOf: worktreeURL.appending(path: "http.txt"), encoding: .utf8) ==
      "http handoff payload\n")
    #expect(
      try String(contentsOf: worktreeURL.appending(path: "README.md"), encoding: .utf8)
        == "initial readme\nhttp uncommitted\n"
    )
  }

  private func assertAuthGuards(host: RunningHost, worktreePath: String) async throws {
    var unauth = URLRequest(url: host.baseURL.appending(path: "v1/handoff/export"))
    unauth.httpMethod = "POST"
    unauth.httpBody = try WireCoding.wireEncoder().encode(HandoffExportRequest(worktreePath: worktreePath))
    let (_, unauthResp) = try await URLSession.shared.data(for: unauth)
    #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

    var withOrigin = unauth
    withOrigin.setValue("Bearer \(host.token)", forHTTPHeaderField: "Authorization")
    withOrigin.setValue("https://evil.example", forHTTPHeaderField: "Origin")
    let (_, originResp) = try await URLSession.shared.data(for: withOrigin)
    #expect((originResp as? HTTPURLResponse)?.statusCode == 403)
  }

  private func postJSON<Response: Decodable>(
    to url: URL,
    token: String,
    body: some Encodable
  ) async throws -> Response {
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try WireCoding.wireEncoder().encode(body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    #expect((resp as? HTTPURLResponse)?.statusCode == 200)
    return try WireCoding.decoder().decode(Response.self, from: data)
  }

  private func startHostServer(dataDir: URL, repoRoot: String, name: String) async throws -> RunningHost {
    try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    let config = HostConfig(port: 0, dataDirectory: dataDir, requireTailscaleIdentity: false, hostName: name)
    let devices = DeviceStore(directory: dataDir)
    let pairing = try await devices.createPairingCode()
    let paired = try await devices.pair(code: pairing.code, deviceName: "Test Client")
    let repos = RepoCatalogSource { now in
      RepoCatalogReading(catalog: RepoCatalog(
        repos: [RepoEntry(id: repoRoot, name: URL(fileURLWithPath: repoRoot).lastPathComponent, kind: .git)],
        asOf: now
      ))
    }
    await repos.poll()
    let server = HostServer(
      config: config,
      registry: SessionRegistry(),
      broker: PermissionBroker(timeout: .seconds(5)),
      devices: devices,
      audit: AuditLog(directory: dataDir),
      repos: repos
    )
    let (portStream, portContinuation) = AsyncStream<Int>.makeStream()
    let task = Task<Void, Never> {
      _ = try? await server.serve(port: 0) { port in
        portContinuation.yield(port)
        portContinuation.finish()
      }
    }
    var iterator = portStream.makeAsyncIterator()
    guard let port = await iterator.next(), let baseURL = URL(string: "http://127.0.0.1:\(port)") else {
      task.cancel()
      throw TimeoutError()
    }
    return RunningHost(baseURL: baseURL, token: paired.token, task: task)
  }
}
