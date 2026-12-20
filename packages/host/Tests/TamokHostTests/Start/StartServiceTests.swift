import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct StartServiceTests {
  #if os(macOS)
    @Test func anExistingCatalogFolderMayUseThePrivateTmpAlias() async throws {
      let world = try await StartWorld.make(fixtureMode: false, catalogPath: "/private/tmp")
      defer { world.cleanup() }
      let options = try await world.service.options(requestId: "alias", repoId: "/private/tmp", path: "/private/tmp")
      #expect(options.path == "/private/tmp" && !options.targets.isEmpty)
      #expect(try await world.source.discover().isEmpty)
    }
  #endif

  @Test func unadvertisedSettingsAndConfiguredResumeRefuseBeforeLaunch() async throws {
    let world = try await StartWorld.make()
    defer { world.cleanup() }
    for (index, selection) in [
      StartSettings(model: "--other"), StartSettings(model: "opus", effort: "--other"),
      StartSettings(model: "haiku", effort: "high"), StartSettings(effort: "high"),
    ].enumerated() {
      let result = await world.service.start(
        world.request,
        requestId: "refuse-\(index)",
        deviceId: world.device,
        settings: selection
      )
      #expect(result.error?.code == .notSupported)
    }
    let result = await world.service.start(
      world.request,
      requestId: "resume-settings",
      deviceId: world.device,
      conversationId: UUID().uuidString,
      settings: StartSettings(model: "opus")
    )
    #expect(result.error?.code == .notSupported)
    #expect(try await world.source.discover().isEmpty)
  }

  /// A configured start names a model or a permission mode; an effort needs a model, and a mode must be this agent's.
  @Test func configuredStartsWithoutAModelOrAValidModeRefuseBeforeLaunch() async throws {
    let world = try await StartWorld.make()
    defer { world.cleanup() }
    for (index, selection) in [
      StartSettings(), StartSettings(effort: "high", permission: .plan), StartSettings(permission: .readOnly),
    ].enumerated() {
      let result = await world.service.start(
        world.request, requestId: "refuse-mode-\(index)", deviceId: world.device, settings: selection
      )
      #expect(result.error?.code == .notSupported, "\(selection)")
    }
    #expect(try await world.source.discover().isEmpty)
  }

  @Test func hostWithoutVerifiedFlagsOffersNoSettingsAndRefusesConfiguredStart() async throws {
    let world = try await StartWorld.make(fixtureMode: false)
    defer { world.cleanup() }
    let place = world.request.place
    let options = try await world.service.options(requestId: "options", repoId: place.repoId, path: place.path)
    #expect(options.launchModels?["claude"] == [])
    let result = await world.service.start(
      world.request,
      requestId: "unsupported",
      deviceId: world.device,
      settings: StartSettings(model: "opus")
    )
    #expect(result.error?.code == .notSupported)
    #expect(try await world.source.discover().isEmpty)
  }

  @Test func cachedCodexModelKeepsItsOwnEffortLevels() throws {
    let data = try Fixture.data("real/codex/launch-models.json")
    #expect(StartModelCatalog.codexOptions(data) == [
      StartModelOption(name: "gpt-6-luna", efforts: ["low", "medium", "high", "xhigh", "max"]),
    ])
  }

  @Test func codexOffersOnlyListedKnownModelsAndTheirOwnEfforts() {
    let data = Data(#"""
    {"models":[
      {"slug":"gpt-6-astra","visibility":"hide","supported_reasoning_levels":[]},
      {"slug":"gpt-6-sol","visibility":"list","supported_reasoning_levels":[{"effort":"high"},{"effort":"bogus"}]},
      {"slug":"other","visibility":"list","supported_reasoning_levels":[]}]}
    """#.utf8)
    #expect(StartModelCatalog.codexOptions(data) == [StartModelOption(name: "gpt-6-sol", efforts: ["high"])])
    #expect(StartModelCatalog.codexOptions(Data()).isEmpty)
  }

  @Test func auditFailurePreventsStarting() async throws {
    let world = try await StartWorld.make()
    defer { world.cleanup() }
    try FileManager.default.createDirectory(at: world.audit.url, withIntermediateDirectories: false)
    let result = await world.service.start(world.request, requestId: "audit-failure", deviceId: world.device)
    #expect(result.error != nil)
    #expect(try await world.source.discover().isEmpty)
  }

  @Test func concurrentDuplicatesStartOnceAndAuditNoBrief() async throws {
    let world = try await StartWorld.make()
    defer { world.cleanup() }
    let request = world.request
    async let first = world.service.start(request, requestId: "same", deviceId: world.device)
    async let second = world.service.start(request, requestId: "same", deviceId: world.device)
    let (a, b) = await (first, second)
    #expect(a == b && a.error == nil && a.sessionId != nil)
    #expect(try await world.source.discover().count == 1)
    let audit = await world.audit.entries()
    #expect(audit.contains { $0.kind == .startSession && $0.result == "ok" && $0.sessionId == a.sessionId })
    let bytes = try Data(contentsOf: world.audit.url)
    #expect(!lossyUTF8(bytes).contains(request.brief))
  }

  @Test func gateRevocationAndCatalogAreEnforced() async throws {
    let world = try await StartWorld.make()
    defer { world.cleanup() }
    var request = world.request
    request.place.path = "/not-in-the-catalog"
    #expect(await world.service.start(request, requestId: "bad-place", deviceId: world.device).error?.code == .refused)
    request = world.request
    for index in 0 ..< 4 {
      #expect(await world.service.start(request, requestId: "ok-\(index)", deviceId: world.device).error == nil)
    }
    #expect(await world.service.start(request, requestId: "limited", deviceId: world.device).error?
      .code == .rateLimited)
    #expect(await world.service.start(request, requestId: "unpaired", deviceId: "missing").error?.code == .unauthorized)
  }

  @Test func resumeMustBelongToFolderAndAgent() async throws {
    let world = try await StartWorld.make()
    defer { world.cleanup() }
    let id = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    #expect(await world.service.start(world.request, requestId: "resume", deviceId: world.device, conversationId: id)
      .error?.code == .refused)
    #expect(try await world.source.discover().isEmpty)
  }

  @Test func aListedConversationResumesInANewSession() async throws {
    let id = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    let world = try await StartWorld.make(conversations: [RecentConversation(
      id: id, agent: .claude, title: "Earlier work", updatedAt: Date()
    )])
    defer { world.cleanup() }
    let result = await world.service.start(
      world.request,
      requestId: "resume",
      deviceId: world.device,
      conversationId: id
    )
    #expect(result.error == nil && result.sessionId != nil)
    #expect(await world.audit.entries().contains { $0.kind == .resumeSession && $0.result == "ok" })
    #expect(try await world.source.discover().count == 1)
  }
}

struct StartWorld {
  let directory: URL
  let source: FixtureSource
  let service: StartService
  let audit: AuditLog
  let device: String
  let devices: DeviceStore
  let request: StartSessionRequest

  static func make(
    conversations: [RecentConversation] = [], fixtureMode: Bool = true, catalogPath: String? = nil,
    repo: RepoEntry? = nil, terminal: (any SessionSource)? = nil,
    indexedConversation: @escaping @Sendable (UUID, StartAgent, String) async throws -> Bool = { _, _, _ in false }
  ) async throws -> StartWorld {
    let directory = try makeTempDirectory()
    let path = repo?.id ?? catalogPath ?? directory.path
    let source = FixtureSource()
    let registry = SessionRegistry()
    await registry.register(terminal ?? source)
    await registry.refreshAll()
    let devices = DeviceStore(directory: directory, previewKeys: FixturePreviewKeys())
    let (code, _) = try await devices.createPairingCode()
    let device = try await devices.pair(code: code, deviceName: "Test").deviceId
    let audit = AuditLog(directory: directory)
    let repos = RepoCatalogSource { date in RepoCatalogReading(catalog: RepoCatalog(
      repos: [repo ?? RepoEntry(id: path, name: "Test", kind: .folder)], asOf: date
    )) }
    await repos.poll()
    let service = StartService(
      registry: registry, repos: repos, gate: WriteGate(), devices: devices, audit: audit, fixtureMode: fixtureMode,
      indexedConversation: indexedConversation, conversations: { _ in conversations }
    )
    return StartWorld(
      directory: directory, source: source, service: service, audit: audit, device: device, devices: devices,
      request: StartSessionRequest(
        sourceId: "fixture", targetId: "fixture", place: StartPlace(repoId: path, path: path),
        agent: .claude, brief: "exact private brief"
      )
    )
  }

  func cleanup() {
    try? FileManager.default.removeItem(at: directory)
  }
}
