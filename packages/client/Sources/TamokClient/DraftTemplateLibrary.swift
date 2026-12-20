import Foundation
import Observation

public struct DraftTemplate: Identifiable, Codable, Equatable {
  public enum Kind: String, Codable, CaseIterable {
    case brief, command
  }

  public let id: String
  public var kind: Kind
  public var name: String
  public var text: String

  public init(kind: Kind, name: String = "", text: String = "") {
    self.init(id: UUID().uuidString, kind: kind, name: name, text: text)
  }

  private init(id: String, kind: Kind, name: String, text: String) {
    self.id = id
    self.kind = kind
    self.name = name
    self.text = text
  }

  public static let builtIns = [
    Self(id: "plan", kind: .brief, name: "Plan a change", text: "Describe the change.\nList the steps and tests."),
    Self(id: "review", kind: .brief, name: "Review changes", text: "Review the current changes and identify risks."),
    Self(id: "help", kind: .command, name: "Help", text: "/help"),
    Self(id: "compact", kind: .command, name: "Compact conversation", text: "/compact"),
  ]
}

@Observable
public final class DraftTemplateLibrary {
  public enum Problem: Error {
    case unavailable, writeFailed, duplicateName, missingName, missingText, missingSlash, builtIn
  }

  public private(set) var saved: [DraftTemplate] = []
  public private(set) var canEdit = false
  private let directory: URL

  public init(directory: URL = URL.applicationSupportDirectory.appending(
    path: "DraftTemplates",
    directoryHint: .isDirectory
  )) {
    self.directory = directory
    reload()
  }

  private var file: URL {
    directory.appending(path: "templates.json")
  }

  public func reload() {
    do {
      let loaded = try JSONDecoder().decode([DraftTemplate].self, from: Data(contentsOf: file))
      var checked: [DraftTemplate] = []
      for template in loaded {
        guard UUID(uuidString: template.id) != nil, !checked.contains(where: { $0.id == template.id }) else {
          throw Problem.unavailable
        }
        try checked.append(validated(template, among: checked))
      }
      saved = checked
      canEdit = true
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      saved = []
      canEdit = true
    } catch {
      // Keep an unreadable library intact, including when protected data is temporarily unavailable.
      canEdit = false
    }
  }

  public func save(_ template: DraftTemplate) throws(Problem) {
    guard canEdit else { throw .unavailable }
    let valid = try validated(template, among: saved)
    var next = saved
    if let index = next.firstIndex(where: { $0.id == valid.id }) {
      next[index] = valid
    } else {
      next.append(valid)
    }
    try persist(next)
  }

  public func remove(_ template: DraftTemplate) throws(Problem) {
    guard canEdit else { throw .unavailable }
    guard saved.contains(where: { $0.id == template.id }) else { throw .builtIn }
    try persist(saved.filter { $0.id != template.id })
  }

  private func validated(_ template: DraftTemplate, among others: [DraftTemplate]) throws(Problem) -> DraftTemplate {
    guard !DraftTemplate.builtIns.contains(where: { $0.id == template.id }) else { throw .builtIn }
    var value = template
    value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.name.isEmpty else { throw .missingName }
    guard !value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .missingText }
    guard value.kind != .command || value.text.hasPrefix("/") else { throw .missingSlash }
    let taken = (DraftTemplate.builtIns + others).contains {
      $0.id != value.id && $0.name.caseInsensitiveCompare(value.name) == .orderedSame
    }
    guard !taken else { throw .duplicateName }
    return value
  }

  private func persist(_ next: [DraftTemplate]) throws(Problem) {
    do {
      var folder = directory
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var attributes = URLResourceValues()
      attributes.isExcludedFromBackup = true
      try folder.setResourceValues(attributes)
      try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
      saved = next
    } catch {
      throw .writeFailed
    }
  }
}
