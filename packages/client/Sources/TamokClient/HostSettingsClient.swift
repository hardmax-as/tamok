import Foundation
import TamokProtocol

// MARK: - Host settings from the phone (TAM-50)

/// Validation of untrusted `settings` and `hookPlan` frames: capped lists and strings.
public nonisolated enum HostSettingsSanitizer {
  static let maxTools = 40
  static let maxDevices = 40
  static let maxFiles = 8
  static let maxEvents = 32
  static let maxText = 200

  public static func sanitized(_ settings: HostSettings) -> HostSettings {
    var copy = settings
    copy.hostName = String(settings.hostName.prefix(HostSettingKey.maxHostNameCharacters))
    copy.restartPending = settings.restartPending.filter { HostSettingKey.all.contains($0) }
    copy.attachmentRetentionDays = settings.attachmentRetentionDays.flatMap {
      HostSettingKey.attachmentRetentionChoices.contains($0) ? $0 : nil
    }
    copy.notificationPreferences = settings.notificationPreferences?.sanitized()
    copy.tools = settings.tools.prefix(maxTools).map { tool in
      var tool = tool
      tool.id = String(tool.id.prefix(64))
      tool.name = String(tool.name.prefix(64))
      tool.hint = tool.hint.map { WireLimits.truncate($0, to: maxText) }
      return tool
    }
    copy.devices = settings.devices.prefix(maxDevices).map { device in
      var device = device
      device.id = String(device.id.prefix(128))
      device.name = String(device.name.prefix(64))
      return device
    }
    return copy
  }

  public static func sanitized(_ plan: HookPlan) -> HookPlan {
    var copy = plan
    copy.id = String(plan.id.prefix(128))
    copy.files = plan.files.prefix(maxFiles).map { file in
      var file = file
      file.agent = String(file.agent.prefix(32))
      file.path = WireLimits.truncate(file.path, to: maxText)
      file.backupPath = file.backupPath.map { WireLimits.truncate($0, to: maxText) }
      file.eventsAdded = file.eventsAdded.prefix(maxEvents).map { String($0.prefix(64)) }
      file.eventsRemoved = file.eventsRemoved.prefix(maxEvents).map { String($0.prefix(64)) }
      return file
    }
    return copy
  }

  public static func sanitized(_ progress: NjunisInstallProgress) -> NjunisInstallProgress {
    var copy = progress
    copy.version = progress.version.map { String($0.prefix(64)) }
    copy.message = progress.message.map { WireLimits.truncate($0, to: maxText) }
    return copy
  }
}

/// The settings requests. Reads (`readSettings`, `planHooks`) may run on their own; every write is called
/// only from a user's tap. Each waits for its `writeResult`; the answer frame lands in the store first.
public extension HostConnection {
  func readLocalModels() async throws(ConnectionError) {
    guard await store.hostStatus?.localModelsVersion == 1 else {
      throw .server(WireError(code: .notSupported, message: "This host does not report local models."))
    }
    let id = Self.requestId()
    try await write(.readLocalModels(requestId: id), id: id, pending: nil)
  }

  func readSettings() async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.readSettings(requestId: id), id: id, pending: nil)
  }

  func updateSettings(_ changes: [SettingChange]) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.updateSettings(requestId: id, changes: changes), id: id, pending: nil)
  }

  func planHooks(_ action: HookPlan.Action) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.planHooks(requestId: id, action: action), id: id, pending: nil)
  }

  func applyHooks(planId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.applyHooks(requestId: id, planId: planId), id: id, pending: nil)
  }

  func restartHost() async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.restartHost(requestId: id), id: id, pending: nil)
  }

  func revokeDevice(_ deviceId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.revokeDevice(requestId: id, deviceId: deviceId), id: id, pending: nil)
  }

  func readNjunisInstallStatus() async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.readNjunisInstallStatus(requestId: id), id: id, pending: nil)
  }

  func installNjunis() async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.installNjunis(requestId: id), id: id, pending: nil)
  }
}

/// A host's `/v1/health`, before pairing: the onboarding's "waiting for your Mac…".
public nonisolated struct HostHealthCheck: Sendable {
  private let session: URLSession

  public init(session: URLSession = .shared) {
    self.session = session
  }

  /// True when tamok-host answers on `endpoint` within 5 s.
  public func isReachable(_ endpoint: HostEndpoint) async -> Bool {
    var request = URLRequest(url: endpoint.healthURL, timeoutInterval: 5)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 4096,
          let body = try? JSONDecoder().decode(Health.self, from: data)
    else { return false }
    return body.status == "ok"
  }

  private struct Health: Decodable {
    var status: String
  }
}

public nonisolated extension HostEndpoint {
  /// `GET /v1/health`: answers without a token.
  var healthURL: URL {
    baseURL.appending(path: "v1/health")
  }
}

extension HostStore {
  func resetSettingsState() {
    hostSettings = nil
    hookPlan = nil
    njunisInstallProgress = nil
  }

  /// The host's settings, local model inventory and hook dry run (TAM-50, TAM-66), capped again here.
  func applySettingsFrame(_ frame: ServerFrame) {
    switch frame {
    case let .localModels(servers):
      var seen: Set<LocalModelServer.Provider> = []
      localModels = servers.prefix(3).filter { seen.insert($0.provider).inserted }.map {
        LocalModelServer(provider: $0.provider, models: $0.models, truncated: $0.truncated)
      }
    case let .settings(value):
      hostSettings = HostSettingsSanitizer.sanitized(value)
    case let .hookPlan(value):
      hookPlan = HostSettingsSanitizer.sanitized(value)
    case let .njunisInstallProgress(value):
      njunisInstallProgress = HostSettingsSanitizer.sanitized(value)
    default: break
    }
  }
}
