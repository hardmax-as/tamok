import Foundation
import TamokProtocol

/// Local to the phone. Only a successful new launch replaces an agent's remembered settings.
public struct StartPreferences {
  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Forgets every agent's remembered launch settings. UI tests start from the CLI defaults with it, so a model one
  /// test chose on a host with models never hides another test's controls on a host without them.
  public func forgetLaunchSettings() {
    for agent in StartAgent.allCases {
      defaults.removeObject(forKey: "start.settings." + agent.rawValue)
    }
  }

  func settings(for agent: StartAgent) -> StartSettings {
    guard let data = defaults.data(forKey: "start.settings." + agent.rawValue),
          let value = try? JSONDecoder().decode(StartSettings.self, from: data) else { return StartSettings() }
    return value
  }

  func remember(_ settings: StartSettings, for agent: StartAgent) {
    defaults.set(try? JSONEncoder().encode(settings), forKey: "start.settings." + agent.rawValue)
  }

  func places(_ key: String) -> [StartLocation.Key] {
    guard let data = defaults.data(forKey: key) else { return [] }
    return (try? JSONDecoder().decode([StartLocation.Key].self, from: data)) ?? []
  }

  func savePlaces(_ places: [StartLocation.Key], key: String) {
    defaults.set(try? JSONEncoder().encode(places), forKey: key)
  }
}

public nonisolated struct StartLocation: Identifiable, Sendable {
  public struct Key: Codable, Hashable, Sendable {
    public let host: String
    public let repo: String
    public let path: String
  }

  public let id: Key
  public let catalogId: String
  public let name: String
  public let hostName: String

  public func matches(_ search: String) -> Bool {
    search.isEmpty || [name, hostName, id.path].contains { $0.localizedCaseInsensitiveContains(search) }
  }
}
