import Foundation
import TamokProtocol

/// Reads and writes the allow-listed keys of `config.json` for the phone (TAM-50). Every other key stays
/// exactly as the user wrote it (values, nesting, unknown keys); the file is replaced atomically with mode
/// 0600. Holds no secrets.
public enum HostSettingsFile {
  /// Why a change was refused. Nothing is written when any change in a batch is refused.
  public enum Refusal: Error, Equatable, Sendable {
    case unknownKey(String)
    case wrongType(String)
    case invalidHostName
    case invalidRetention
    case invalidKeepAwakeMode
    case invalidNotificationPreferences
    case empty
    case notAnObject

    public var message: String {
      switch self {
      case let .unknownKey(key): "The phone may not change \"\(key.prefix(64))\"; edit config.json on the Mac"
      case let .wrongType(key): "\"\(key)\" needs a different kind of value"
      case .invalidHostName:
        "The host name must be 1 to \(HostSettingKey.maxHostNameCharacters) characters, without control characters"
      case .invalidRetention: "Attachments can be kept 1, 7 or 30 days, or until deleted on the Mac (0)"
      case .invalidKeepAwakeMode: "Keep Awake must be off, whileWorking, or always"
      case .invalidNotificationPreferences: "Notification preferences are invalid or exceed the allowed limits"
      case .empty: "No change was sent"
      case .notAnObject: "config.json on the Mac is not a JSON object; fix it there first"
      }
    }
  }

  /// Checks a batch against the allow-list and value rules, and returns it with host names trimmed.
  public static func validate(_ changes: [SettingChange]) throws(Refusal) -> [SettingChange] {
    guard !changes.isEmpty, changes.count <= HostSettingKey.all.count * 2 else { throw .empty }
    return try changes.map { change throws(Refusal) -> SettingChange in
      guard HostSettingKey.all.contains(change.key) else { throw .unknownKey(change.key) }
      switch (HostSettingKey.stringKeys.contains(change.key), change.value) {
      case (false, .bool):
        return change
      case let (true, .string(text)):
        return try validateString(text, key: change.key)
      default:
        throw .wrongType(change.key)
      }
    }
  }

  private static func validateString(_ text: String, key: String) throws(Refusal) -> SettingChange {
    switch key {
    case HostSettingKey.attachmentRetentionDays:
      guard let days = Int(text), HostSettingKey.attachmentRetentionChoices.contains(days) else {
        throw .invalidRetention
      }
      return SettingChange(key: key, value: .string(String(days)))
    case HostSettingKey.keepAwakeMode:
      guard let mode = KeepAwakeMode(rawValue: text) else { throw .invalidKeepAwakeMode }
      return SettingChange(key: key, value: .string(mode.rawValue))
    case HostSettingKey.notificationPreferences:
      guard let preferences = NotificationPreferences.validateSettingValue(text),
            let encoded = preferences.encodedSettingValue()
      else { throw .invalidNotificationPreferences }
      return SettingChange(key: key, value: .string(encoded))
    default:
      let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, name.count <= HostSettingKey.maxHostNameCharacters,
            !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      else { throw .invalidHostName }
      return SettingChange(key: key, value: .string(name))
    }
  }

  /// The parsed file, or an empty one when it does not exist.
  static func read(directory: URL) throws -> HostConfig.File {
    guard let data = try? Data(contentsOf: url(directory)), !data.isEmpty else { return HostConfig.File() }
    return try JSONDecoder().decode(HostConfig.File.self, from: data)
  }

  /// Validates `changes`, then writes them into config.json, keeping every other key.
  public static func write(_ changes: [SettingChange], directory: URL) throws {
    let valid = try validate(changes)
    try SecureFile.ensureDirectory(directory)
    let fileURL = url(directory)
    var object: [String: Any] = [:]
    if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
      guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw Refusal.notAnObject
      }
      object = parsed
    }
    for change in valid {
      let value: Any = switch change.value {
      case let .bool(flag):
        flag
      case let .string(text) where change.key == HostSettingKey.notificationPreferences:
        try JSONSerialization.jsonObject(with: Data(text.utf8))
      case let .string(text):
        text
      }
      let path = change.key.split(separator: ".").map(String.init)
      if path.count == 2 {
        var nested = object[path[0]] as? [String: Any] ?? [:]
        nested[path[1]] = value
        object[path[0]] = nested
      } else {
        object[change.key] = value
      }
    }
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try SecureFile.write(data, to: fileURL)
  }

  static func url(_ directory: URL) -> URL {
    directory.appendingPathComponent("config.json")
  }
}
