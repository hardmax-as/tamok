import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// "Save in the repository": an uploaded attachment copied into the session's folder at the path the user saw: only
/// while the session is in the folder the user saw, only inside the git work tree holding it, never through a
/// symbolic link, never over a file.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct RepositoryAttachmentTests {
  struct World {
    let service: AttachmentService
    let session: SessionSummary
    let folder: URL
    let stored: String
    let bytes: Data

    let choice: RepositoryAttachmentTarget

    func save(_ path: String, folder chosen: String? = nil, in session: SessionSummary? = nil) async throws
      -> AttachmentStore.StoredFile
    {
      try await service.copyIntoRepository(
        storedName: stored, relativePath: path,
        target: chosen.map { .init(folder: $0, identity: choice.identity) } ?? choice,
        session: session ?? self.session
      )
    }
  }

  /// A fresh folder by its real path: the temporary directory itself is reached through `/var`, a symbolic link.
  private static func realFolder() throws -> URL {
    let made = try makeTempDirectory()
    let resolved = try #require(realpath(made.path, nil))
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
  }

  private static func gitInit(_ folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["init", "-q", folder.path]
    git.standardOutput = FileHandle.nullDevice
    git.standardError = FileHandle.nullDevice
    try git.run()
    git.waitUntilExit()
    try #require(git.terminationStatus == 0)
  }

  private static func session(_ cwd: String, id: String = "zmx:repo") -> SessionSummary {
    SessionSummary(
      id: id, title: "t", agent: "claude", source: "zmx", cwd: cwd, state: .idle, statusSource: .hook,
      updatedAt: Date(), repoRoot: cwd, capabilities: [.sendText, .storeAttachmentInRepository]
    )
  }

  /// A session in `folder` (a git work tree unless `repository` is false) with one uploaded attachment.
  func world(folder given: URL? = nil, repository: Bool = true, home: String = NSHomeDirectory()) async throws
    -> World
  {
    let data = try makeTempDirectory()
    let folder = try given ?? Self.realFolder().appending(path: "app")
    if repository {
      try Self.gitInit(folder)
    } else {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let store = AttachmentStore(dataDirectory: data)
    let session = Self.session(folder.path)
    let bytes = FixtureAttachments.loginScreenPNG()
    let chunk = AttachmentChunk(
      uploadId: "u1", name: "login.png", totalBytes: bytes.count, offset: 0, data: bytes, isLast: true
    )
    let stored = try #require(try await store.receive(chunk, sessionId: session.id, deviceId: "phone"))
    let service = AttachmentService(store: store, changes: ChangesService(), home: home)
    let choice = (try? Self.target(folder.path)) ?? .init(folder: folder.path, identity: "unavailable")
    return World(service: service, session: session, folder: folder, stored: stored.name, bytes: bytes, choice: choice)
  }

  private static func target(_ path: String) throws -> RepositoryAttachmentTarget {
    let opened = try RepositoryAttachmentFolder.open(path)
    defer { close(opened.fd) }
    return opened.target
  }

  @Test func aReplacementCheckoutAtTheSamePathIsRefused() async throws {
    let world = try await world()
    try FileManager.default.moveItem(at: world.folder, to: world.folder.appendingPathExtension("old"))
    try Self.gitInit(world.folder)
    await #expect(throws: WireError.self) { try await world.save("attachments/design.png") }
    #expect(Self.entries(world.folder).isEmpty)
  }

  @Test func aReplacedSessionFolderInsideTheSameCheckoutIsRefused() async throws {
    let world = try await world()
    let sub = world.folder.appending(path: "Sources")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
    let chosen = try Self.target(sub.path)
    try FileManager.default.moveItem(at: sub, to: sub.appendingPathExtension("old"))
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
    await #expect(throws: WireError.self) {
      try await world.service.copyIntoRepository(
        storedName: world.stored,
        relativePath: "attachments/x.png",
        target: chosen,
        session: Self.session(sub.path)
      )
    }
    #expect(Self.entries(sub).isEmpty)
  }

  @Test func aReplacedAttachmentsDirectoryIsRefusedBeforeCreation() async throws {
    let world = try await world()
    let dir = world.folder.appending(path: "attachments")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let choice = try Self.target(world.folder.path)
    try FileManager.default.moveItem(at: dir, to: dir.appendingPathExtension("old"))
    await #expect(throws: WireError.self) {
      try await world.service.copyIntoRepository(
        storedName: world.stored,
        relativePath: "attachments/login.png",
        target: choice,
        session: world.session
      )
    }
    #expect(!FileManager.default.fileExists(atPath: dir.path))
  }

  private static func entries(_ folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != ".git" }.sorted()
  }

  @Test func copiesIntoANewFolderInsideTheRepository() async throws {
    let world = try await world()
    let saved = try await world.save("attachments/login.png")
    #expect(saved.path == world.folder.path + "/attachments/login.png")
    #expect(saved.byteCount == world.bytes.count && saved.kind == .image && saved.contentType == "image/png")
    #expect(try Data(contentsOf: URL(fileURLWithPath: saved.path)) == world.bytes)

    // A session in a folder below the work tree's root saves relative to its own folder.
    let sub = world.folder.appending(path: "Sources")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let below = try await world.service.copyIntoRepository(
      storedName: world.stored,
      relativePath: "login.png",
      target: Self.target(sub.path),
      session: Self.session(sub.path)
    )
    #expect(below.path == sub.path + "/login.png")
  }

  @Test func neverReplacesAFileOrFollowsALinkInsideTheRepository() async throws {
    let world = try await world()
    let existing = world.folder.appending(path: "notes.png")
    try Data("mine".utf8).write(to: existing)
    let outside = try Self.realFolder()
    try FileManager.default.createSymbolicLink(at: world.folder.appending(path: "out"), withDestinationURL: outside)
    try FileManager.default.createSymbolicLink(
      at: world.folder.appending(path: "leaf.png"), withDestinationURL: outside.appending(path: "leaf.png")
    )
    for path in ["notes.png", "out/login.png", "leaf.png"] {
      await #expect(throws: WireError.self, "\(path)") { try await world.save(path) }
    }
    #expect(try Data(contentsOf: existing) == Data("mine".utf8), "the existing file is untouched")
    #expect(Self.entries(outside).isEmpty, "nothing left the repository")
  }

  @Test func refusesPathsOutsideTheFolderAndUnknownUploads() async throws {
    let world = try await world()
    for path in ["../escape.png", "/tmp/abs.png", ".git/hooks/pre-commit", "a/./b.png", "", "a//b.png", ".gitignore"] {
      await #expect(throws: WireError.self, "\(path)") { try await world.save(path) }
    }
    for name in ["../\(world.stored)", "missing.png", ".hidden", ""] {
      await #expect(throws: WireError.self, "\(name)") {
        try await world.service.copyIntoRepository(
          storedName: name, relativePath: "attachments/x.png", target: world.choice, session: world.session
        )
      }
    }
    var history = world.session
    history.cwd = nil
    await #expect(throws: SourceError.notSupported) { try await world.save("x.png", in: history) }
  }

  /// Review 16: a shell in a folder that is not a git work tree had the capability, and the host wrote there.
  @Test func aFolderOutsideAnyRepositoryIsRefusedAndNothingIsMade() async throws {
    let world = try await world(repository: false)
    await #expect(throws: WireError.self) { try await world.save("attachments/login.png") }
    #expect(Self.entries(world.folder).isEmpty)
  }

  /// The home folder may itself be a git work tree (dotfiles); the copy never writes into it or above it.
  @Test func aRepositoryThatIsOrHoldsTheHomeFolderIsRefused() async throws {
    let base = try Self.realFolder()
    let home = base.appending(path: "home")
    let atHome = try await world(folder: home, home: home.path)
    await #expect(throws: WireError.self) { try await atHome.save("attachments/login.png") }
    let above = try await world(folder: base.appending(path: "dotfiles"), home: base.path + "/dotfiles/me")
    await #expect(throws: WireError.self) { try await above.save("attachments/login.png") }
    #expect(Self.entries(home).isEmpty && Self.entries(base.appending(path: "dotfiles")).isEmpty)
  }

  /// Review 16: the folder was opened by its path, so a symbolic link above it redirected the copy.
  @Test func aFolderReachedThroughASymbolicLinkIsRefused() async throws {
    let base = try Self.realFolder()
    let real = base.appending(path: "real/app")
    try Self.gitInit(real)
    try FileManager.default.createSymbolicLink(
      at: base.appending(path: "link"), withDestinationURL: base.appending(path: "real")
    )
    let world = try await world(folder: base.appending(path: "link/app"))
    await #expect(throws: WireError.self) { try await world.save("attachments/login.png") }
    #expect(Self.entries(real).isEmpty, "nothing was written through the link")
  }

  @Test func aParentReplacedByALinkAfterTheChoiceIsRefused() async throws {
    let base = try Self.realFolder()
    let world = try await world(folder: base.appending(path: "work/app"))
    // After the tap, the session's parent folder is swapped for a link to another repository.
    let elsewhere = base.appending(path: "elsewhere")
    try Self.gitInit(elsewhere.appending(path: "app"))
    try FileManager.default.moveItem(at: base.appending(path: "work"), to: base.appending(path: "work-old"))
    try FileManager.default.createSymbolicLink(at: base.appending(path: "work"), withDestinationURL: elsewhere)
    await #expect(throws: WireError.self) { try await world.save("attachments/login.png") }
    #expect(Self.entries(elsewhere.appending(path: "app")).isEmpty)
    #expect(Self.entries(base.appending(path: "work-old/app")).isEmpty)
  }

  /// Review 16: the tap named only a relative path, so a session that moved from repository A to B saved into B.
  @Test func aSessionThatMovedToAnotherRepositoryIsRefusedBeforeAnythingIsMade() async throws {
    let world = try await world()
    let other = try Self.realFolder().appending(path: "other")
    try Self.gitInit(other)
    await #expect(throws: WireError.self) {
      try await world.save("attachments/login.png", folder: world.folder.path, in: Self.session(other.path))
    }
    #expect(Self.entries(other).isEmpty && Self.entries(world.folder).isEmpty)
  }
}

extension RepositoryAttachmentTests {
  private func upload(_ client: WSClient, _ id: String, png: Data) async throws -> String {
    let chunk = AttachmentChunk(
      uploadId: id,
      name: "login.png",
      totalBytes: png.count,
      offset: 0,
      data: png,
      isLast: true
    )
    try await client.send(.uploadAttachment(requestId: "up-" + id, sessionId: "fixture:repo", chunk: chunk))
    return try await client.receive { $0.storedAttachment }.name
  }

  @Test func aDeviceSavesOverItsConnectionAndTheCopyIsAudited() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let folder = try Self.realFolder().appending(path: "app")
    try Self.gitInit(folder)
    var repo = Self.session(folder.path, id: "repo")
    repo.source = "fixture"
    repo.capabilities = [.readScreen, .sendText]
    var plain = repo
    plain.id = "plain"
    plain.repoRoot = nil
    await host.fixture.add(repo)
    await host.fixture.add(plain)
    await host.runtime.registry.refresh(sourceID: "fixture")
    let offered = try #require(await host.runtime.registry.session("fixture:repo")?.repositoryAttachmentTarget)
    #expect(try offered == (Self.target(folder.path)))
    #expect(await host.runtime.registry.session("fixture:plain")?.repositoryAttachmentTarget == nil)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    let png = FixtureAttachments.loginScreenPNG()
    let chunk = AttachmentChunk(
      uploadId: "u", name: "login.png", totalBytes: png.count, offset: 0, data: png, isLast: true
    )
    try await client.send(.uploadAttachment(requestId: "up", sessionId: "fixture:repo", chunk: chunk))
    let uploaded = try await client.receive { $0.storedAttachment }
    try await client.send(.saveRepositoryAttachment(
      requestId: "moved", sessionId: "fixture:repo", storedName: uploaded.name, path: "attachments/login.png",
      target: .init(folder: "/Users/demo/elsewhere", identity: "old"), operationId: "op-moved"
    ))
    #expect(try await client.receive { $0.writeResult("moved") }?.code == .refused)
    try await client.send(.saveRepositoryAttachment(
      requestId: "save", sessionId: "fixture:repo", storedName: uploaded.name, path: "attachments/login.png",
      target: offered, operationId: "op-1"
    ))
    let saved = try await client.receive { $0.storedAttachment?.requestId == "save" ? $0.storedAttachment : nil }
    #expect(try await client.receive { $0.writeResult("save") } == nil)
    #expect(saved.path == folder.path + "/attachments/login.png")
    #expect(try Data(contentsOf: URL(fileURLWithPath: saved.path)) == png)
    let entries = await host.runtime.audit.outcomes().filter { $0.kind == .storeAttachmentInRepository }
    #expect(entries.map(\.result) == ["refused", "ok"])
    #expect(entries.allSatisfy { $0.detail == "attachments/login.png" })
  }

  private func addRepository(at folder: URL, to host: TestHost) async throws {
    try Self.gitInit(folder)
    var repo = Self.session(folder.path, id: "repo")
    repo.source = "fixture"
    repo.capabilities = [.readScreen, .sendText]
    await host.fixture.add(repo)
    await host.runtime.registry.refresh(sourceID: "fixture")
  }

  /// Replaces the checkout at `folder` and returns the destination the host offers once it has seen the replacement.
  /// A refresh while the folder was half replaced offers none, and a save would be refused as not supported.
  private func replaceCheckout(_ folder: URL, on host: TestHost) async throws -> RepositoryAttachmentTarget {
    try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("original"))
    try Self.gitInit(folder)
    let replacement = folder.appending(path: "attachments")
    try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: false)
    await host.runtime.registry.refresh(sourceID: "fixture")
    return try #require(await host.runtime.registry.session("fixture:repo")?.repositoryAttachmentTarget)
  }

  /// Review 16: the copy succeeded but its reply was lost. The phone uploads again and repeats the same operation; the
  /// host answers with the first result. Another operation that meets the existing file is refused, as before.
  @Test(arguments: [false, true])
  func aRepeatedOperationGetsTheFirstResultAndAnotherOneIsRefused(destinationChanged: Bool) async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let folder = try Self.realFolder().appending(path: "app")
    try await addRepository(at: folder, to: host)
    let device = try await host.pairDevice()
    let png = FixtureAttachments.loginScreenPNG()
    let target = try Self.target(folder.path)
    func save(_ client: WSClient, _ stored: String, request: String, operation: String) async throws {
      try await client.send(.saveRepositoryAttachment(
        requestId: request, sessionId: "fixture:repo", storedName: stored, path: "attachments/login.png",
        target: target, operationId: operation
      ))
    }

    let first = host.connect(token: device.token)
    try await first.hello(deviceId: device.deviceId)
    _ = try await first.receive()
    try await save(first, upload(first, "u1", png: png), request: "save", operation: "op-1")
    let saved = try await first.receive { $0.storedAttachment?.requestId == "save" ? $0.storedAttachment : nil }
    // The reply is lost with the connection; the phone retries over a new one.
    first.close()
    let retry = host.connect(token: device.token)
    defer { retry.close() }
    try await retry.hello(deviceId: device.deviceId)
    _ = try await retry.receive()
    if destinationChanged {
      var altered = png
      altered[altered.index(before: altered.endIndex)] ^= 1
      try altered.write(to: URL(fileURLWithPath: saved.path))
      try await save(retry, upload(retry, "u-changed", png: png), request: "changed", operation: "op-1")
      #expect(try await retry.receive { $0.writeResult("changed") }?.code == .refused)
      #expect(try Data(contentsOf: URL(fileURLWithPath: saved.path)) == altered)
      return
    }
    try await save(retry, upload(retry, "u2", png: png), request: "again", operation: "op-1")
    let again = try await retry.receive { $0.storedAttachment?.requestId == "again" ? $0.storedAttachment : nil }
    #expect(try await retry.receive { $0.writeResult("again") } == nil)
    #expect(again.path == saved.path && again.byteCount == saved.byteCount)
    #expect(Self.entries(folder.appending(path: "attachments")) == ["login.png"], "one file, written once")

    try await save(retry, upload(retry, "u3", png: png), request: "other", operation: "op-2")
    #expect(try await retry.receive { $0.writeResult("other") }?.code == .refused, "an existing file is never replaced")
    try FileManager.default.removeItem(atPath: saved.path)
    try await save(retry, upload(retry, "u4", png: png), request: "gone", operation: "op-1")
    #expect(try await retry.receive { $0.writeResult("gone") } == nil, "with the file gone, the save runs again")
    #expect(FileManager.default.fileExists(atPath: saved.path))

    // Even a matching receipt and an identically sized file cannot authorize the replacement checkout.
    let offered = try await replaceCheckout(folder, on: host)
    #expect(offered.identity != target.identity)
    try png.write(to: URL(fileURLWithPath: saved.path))
    try await save(retry, upload(retry, "u5", png: png), request: "replaced", operation: "op-1")
    #expect(try await retry.receive { $0.writeResult("replaced") }?.code == .refused)
  }
}
