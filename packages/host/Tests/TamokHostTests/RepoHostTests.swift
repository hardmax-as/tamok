import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-22 end to end over the WebSocket: the repo catalog after the snapshot, and logos on request.
@Suite(.timeLimit(.minutes(5)))
struct RepoHostTests {
  @Test func aClientGetsTheCatalogAfterTheSnapshotAndALogoOnRequest() async throws {
    let repos = FixtureDemo.repoSource()
    let host = try await TestHost.start(repos: repos)
    defer { Task { await host.stop() } }
    try await eventually { await repos.latest != nil }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    let frames = try await client.receive { frames in frames.contains { $0.repoCatalog != nil } }
    guard case .snapshot = frames.first else {
      Issue.record("expected the snapshot first")
      return
    }
    let catalog = try #require(frames.lazy.compactMap(\.repoCatalog).first)
    #expect(catalog.repos.map(\.name) == ["shop", "api", "engine", "infra", "marketing-site", "Notes"])
    #expect(catalog.repos.first?.logo?.hash == RepoLogoFinder.hash(FixtureDemo.fixtureLogo))

    try await client.send(.readRepoLogo(requestId: "logo-1", repoId: "/Users/demo/dev/shop"))
    let answer = try await client.receive { frames in frames.contains { $0.writeResult("logo-1") != nil } }
    let logo = try #require(answer.lazy.compactMap(\.repoLogo).first)
    #expect(logo.data == FixtureDemo.fixtureLogo && logo.contentType == "image/png")
    #expect(answer.last?.writeResult("logo-1") == .some(nil))

    // A repo without a logo (or one the catalog does not list) gets an error and no image.
    try await client.send(.readRepoLogo(requestId: "logo-2", repoId: "/Users/demo/dev/api"))
    let refused = try await client.receive { frames in frames.contains { $0.writeResult("logo-2") != nil } }
    #expect(refused.last?.writeResult("logo-2")??.code == .notSupported)
    #expect(!refused.contains { $0.repoLogo != nil })
  }

  @Test func aHostWithoutACatalogSendsNone() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    try await client.send(.readRepoLogo(requestId: "logo-3", repoId: "/x"))
    let frames = try await client.receive { frames in frames.contains { $0.writeResult("logo-3") != nil } }
    #expect(!frames.contains { $0.repoCatalog != nil })
    #expect(frames.last?.writeResult("logo-3")??.code == .notSupported)
  }

  @Test func fixtureModeServesTheDemoCatalogWithAnIdleRepoAndFolder() async {
    let source = SourceRegistration.repoCatalog(fixtures: true)
    await source.poll()
    let repos = await source.latest?.catalog.repos ?? []
    #expect(repos.count == 6)
    #expect(repos.contains { $0.name == "marketing-site" && $0.worktrees?.count == 2 })
    #expect(repos.contains { $0.kind == .folder })
    #expect(await source.logo(repoId: "/Users/demo/dev/shop")?.data == FixtureDemo.fixtureLogo)
  }
}

extension ServerFrame {
  var repoCatalog: RepoCatalog? {
    guard case let .repos(value) = self else { return nil }
    return value
  }

  var repoLogo: RepoLogo? {
    guard case let .repoLogo(value) = self else { return nil }
    return value
  }
}
