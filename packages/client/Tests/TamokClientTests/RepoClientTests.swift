import CryptoKit
import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// The repo catalog and logos on the app side (TAM-22): the store caps the catalog again, keeps a logo only
/// when it is the image the catalog announced, and the demo host has three repos with worktrees and idle ones.
@Suite(.timeLimit(.minutes(5)))
struct RepoClientTests {
  static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
  static var pngHash: String {
    SHA256.hash(data: png).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  static func catalog(logoHash: String? = pngHash) -> ServerFrame {
    .repos(RepoCatalog(repos: [
      RepoEntry(
        id: "/dev/shop", name: "shop", kind: .git,
        logo: logoHash.map { RepoLogoInfo(hash: $0, contentType: "image/png", byteCount: png.count) }
      ),
      RepoEntry(id: "/dev/api", name: "api", kind: .git),
    ], asOf: Date()))
  }

  @Test func theStoreKeepsTheCatalogAndCapsItAgain() {
    let store = HostStore()
    #expect(store.repoCatalog == nil)
    store.apply(Self.catalog())
    #expect(store.repoCatalog?.repos.map(\.name) == ["shop", "api"])

    let worktrees = (0 ..< 90).map { WorktreeEntry(path: "/w/\($0)", branch: nil, isMain: $0 == 0) }
    let many = (0 ..< 300).map { index in
      RepoEntry(id: "/r/\(index)", name: String(repeating: "n", count: 5000), kind: .git, worktrees: worktrees)
    }
    store.apply(.repos(RepoCatalog(repos: many, asOf: Date())))
    #expect(store.repoCatalog?.repos.count == WireLimits.maxRepos)
    #expect(store.repoCatalog?.repos.first?.worktrees?.count == WireLimits.maxWorktreesPerRepo)
    #expect((store.repoCatalog?.repos.first?.name.count ?? .max) <= WireLimits.maxPreviewCharacters)
    store.reset()
    #expect(store.repoCatalog == nil && store.repoLogos.isEmpty)
  }

  @Test func aLogoIsKeptOnlyWhenItIsTheImageTheCatalogAnnounced() {
    let store = HostStore()
    let logo = { (repo: String, data: Data, hash: String) in
      ServerFrame.repoLogo(RepoLogo(repoId: repo, hash: hash, contentType: "image/png", data: data))
    }
    store.apply(logo("/dev/shop", Self.png, Self.pngHash))
    #expect(store.logo(for: "/dev/shop") == nil, "no catalog yet")
    store.apply(Self.catalog())
    #expect(store.needsLogo("/dev/shop") && !store.needsLogo("/dev/api"))
    store.apply(logo("/dev/shop", Self.png + Data([9]), Self.pngHash))
    #expect(store.logo(for: "/dev/shop") == nil, "bytes that do not match the hash are dropped")
    store.apply(logo("/dev/api", Self.png, Self.pngHash))
    #expect(store.logo(for: "/dev/api") == nil, "a repo without an announced logo")
    store.apply(logo("/dev/shop", Self.png, Self.pngHash))
    #expect(store.logo(for: "/dev/shop")?.data == Self.png)
    #expect(!store.needsLogo("/dev/shop"))

    // A new catalog with another image forgets the old one.
    store.apply(Self.catalog(logoHash: "0000000000000000"))
    #expect(store.logo(for: "/dev/shop") == nil && store.needsLogo("/dev/shop"))
  }

  @Test func eachLogoIsAskedForOnceUntilCancelledOrReconnected() {
    let store = HostStore()
    store.apply(Self.catalog())
    #expect(store.beginLogoRequest("/dev/shop"))
    #expect(!store.beginLogoRequest("/dev/shop"))
    #expect(!store.beginLogoRequest("/dev/api"))

    // Failure/cancellation releases the request so a subsequent attempt can retry.
    store.cancelLogoRequest("/dev/shop", hash: Self.pngHash)
    #expect(store.beginLogoRequest("/dev/shop"))
    #expect(!store.beginLogoRequest("/dev/shop"))

    // Disconnect and reconnect clear in-flight requests so missing logos are fetched again.
    store.setConnection(.reconnecting(since: Date(), attempt: 1))
    #expect(store.beginLogoRequest("/dev/shop"))
    store.setConnection(.live, liveID: UUID())
    #expect(store.beginLogoRequest("/dev/shop"))
  }

  @Test func theDemoHostHasThreeReposWithWorktreesAnIdleRepoAndALogo() async {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await eventually { store.repoCatalog != nil }
    let repos = store.repoCatalog?.repos ?? []
    let busy = Set(store.sessions.values.compactMap { $0.repoRoot ?? $0.cwd })
    #expect(repos.count { busy.contains($0.id) } == 3)
    #expect(repos.contains { !busy.contains($0.id) && $0.kind == .git && ($0.worktrees?.count ?? 0) > 1 })
    #expect(repos.contains { $0.kind == .folder })
    let withLogo = repos.first { $0.logo != nil }
    #expect(withLogo != nil)
    if let withLogo {
      try? await connection.readRepoLogo(repoId: withLogo.id)
      #expect(store.logo(for: withLogo.id) != nil)
    }
    await connection.stop()
  }
}
