import TamokProtocol

public extension HostClient {
  func readSettings() async throws(ConnectionError) {
    throw .notConnected
  }

  func updateSettings(_: [SettingChange]) async throws(ConnectionError) {
    throw .notConnected
  }

  func planHooks(_: HookPlan.Action) async throws(ConnectionError) {
    throw .notConnected
  }

  func applyHooks(planId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func restartHost() async throws(ConnectionError) {
    throw .notConnected
  }

  func revokeDevice(_: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func readNjunisInstallStatus() async throws(ConnectionError) {
    throw .notConnected
  }

  func installNjunis() async throws(ConnectionError) {
    throw .notConnected
  }
}

public extension ConnectionHostClient {
  func readSettings() async throws(ConnectionError) {
    try await connection.readSettings()
  }

  func updateSettings(_ changes: [SettingChange]) async throws(ConnectionError) {
    try await connection.updateSettings(changes)
  }

  func planHooks(_ action: HookPlan.Action) async throws(ConnectionError) {
    try await connection.planHooks(action)
  }

  func applyHooks(planId: String) async throws(ConnectionError) {
    try await connection.applyHooks(planId: planId)
  }

  func restartHost() async throws(ConnectionError) {
    try await connection.restartHost()
  }

  func revokeDevice(_ deviceId: String) async throws(ConnectionError) {
    try await connection.revokeDevice(deviceId)
  }

  func readNjunisInstallStatus() async throws(ConnectionError) {
    try await connection.readNjunisInstallStatus()
  }

  func installNjunis() async throws(ConnectionError) {
    try await connection.installNjunis()
  }
}
