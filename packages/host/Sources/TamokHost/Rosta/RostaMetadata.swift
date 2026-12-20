#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Private file I/O, session name validation, labels, and tracked environment for Rosta.
enum RostaMetadata {
  static let maxLabelCount = 64
  static let maxLabelKeyBytes = 64
  static let maxLabelValueBytes = 256
  static let maxMetadataBytes = 64 * 1024

  struct SessionMeta: Codable, Equatable, Sendable {
    let cwd: String
    let shell: String
    let createdAt: String
    let command: String?
  }

  struct ActiveRun: Codable, Equatable, Sendable {
    let runId: String
    let statusFile: String
    let startedAt: String
  }

  /// Validates a single safe path component for `<sessionsDir>/<name>/keeper.v1`.
  static func isValidSessionName(_ name: String) -> Bool {
    guard !name.isEmpty, name.utf8.count <= 48, name != ".", name != "..",
          !name.contains(".."), !name.contains("/")
    else { return false }
    return name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,47}/) != nil
  }

  /// Verifies that `<sessionsDir>/<name>/keeper.v1` fits within `sockaddr_un.sun_path`.
  static func fitsUnixSocketPath(sessionsDirectory: String, name: String) -> Bool {
    let path = sessionsDirectory + "/" + name + "/keeper.v1"
    return path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
  }

  /// Resolves `.` to `ROSTA_SESSION` or `TAMOK_ROSTA_SESSION` when set.
  static func resolveSessionName(_ raw: String, environment: [String: String]) throws -> String {
    let resolved: String
    if raw == "." {
      guard let current = [environment["ROSTA_SESSION"], environment["TAMOK_ROSTA_SESSION"]]
        .compactMap(\.self).first(where: { !$0.isEmpty })
      else {
        throw RostaError("Session '.' requires ROSTA_SESSION or TAMOK_ROSTA_SESSION to be set.")
      }
      resolved = current
    } else {
      resolved = raw
    }
    guard isValidSessionName(resolved) else {
      throw RostaError("Invalid session name '\(resolved)'.")
    }
    return resolved
  }

  static func sessionDirectoryPath(root: String, name: String) -> String {
    root + "/" + name
  }

  static func readPrivateJSON<T: Decodable>(_ type: T.Type, in sessionDir: String, file: String) -> T? {
    guard let data = readPrivateFile(in: sessionDir, file: file, maxBytes: maxMetadataBytes) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  static func writePrivateJSON(_ value: some Encodable, in sessionDir: String, file: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try writePrivateFile(encoder.encode(value), in: sessionDir, file: file)
  }

  static func readPrivateFile(in sessionDir: String, file: String, maxBytes: Int) -> Data? {
    let dirFD = openPrivateSessionDir(sessionDir)
    guard dirFD >= 0 else { return nil }
    defer { PlatformC.close(dirFD) }
    let fd = openat(dirFD, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { PlatformC.close(fd) }
    var info = stat()
    guard PlatformC.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid()
    else { return nil }
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while out.count <= maxBytes {
      let n = PlatformC.read(fd, &buf, buf.count)
      if n > 0 {
        guard out.count + n <= maxBytes else { return nil }
        out.append(buf, count: n)
      } else if n == 0 {
        return out
      } else if errno != EINTR {
        return nil
      }
    }
    return nil
  }

  static func writePrivateFile(_ data: Data, in sessionDir: String, file: String) throws {
    let dirFD = openPrivateSessionDir(sessionDir)
    guard dirFD >= 0 else { throw RostaError("Cannot open private session directory.") }
    defer { PlatformC.close(dirFD) }
    let tempName = ".\(file).tmp.\(UUID().uuidString.prefix(8))"
    let fd = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw RostaError("Cannot create private metadata file.") }
    var committed = false
    defer {
      PlatformC.close(fd)
      if !committed {
        _ = unlinkat(dirFD, tempName, 0)
      }
    }
    try writeAll(data, to: fd)
    guard fchmod(fd, 0o600) == 0, renameat(dirFD, tempName, dirFD, file) == 0 else {
      throw RostaError("Cannot commit private metadata file.")
    }
    committed = true
  }

  static func removePrivateFile(in sessionDir: String, file: String) {
    let dirFD = openPrivateSessionDir(sessionDir)
    guard dirFD >= 0 else { return }
    defer { PlatformC.close(dirFD) }
    _ = unlinkat(dirFD, file, 0)
  }

  static func openPrivateSessionDir(_ sessionDir: String) -> Int32 {
    let fd = PlatformFile.openNoFollowAny(sessionDir, flags: O_DIRECTORY | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return -1 }
    var info = stat()
    guard PlatformC.fstat(fd, &info) == 0, info.st_uid == geteuid(), (info.st_mode & 0o777) == 0o700 else {
      PlatformC.close(fd)
      return -1
    }
    return fd
  }

  static func writeAll(_ data: Data, to fd: Int32) throws {
    try data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var offset = 0
      while offset < raw.count {
        let written = PlatformC.write(fd, base + offset, raw.count - offset)
        if written > 0 {
          offset += written
        } else if written < 0, errno == EINTR {
          continue
        } else {
          throw RostaError("Failed writing file data.")
        }
      }
    }
  }
}

extension RostaMetadata {
  static func loadLabels(in sessionDir: String) -> [String: String] {
    readPrivateJSON([String: String].self, in: sessionDir, file: "labels.json") ?? [:]
  }

  static func saveLabels(_ labels: [String: String], in sessionDir: String) throws {
    guard labels.count <= maxLabelCount else {
      throw RostaError("A session may have at most \(maxLabelCount) labels.")
    }
    if labels.isEmpty {
      removePrivateFile(in: sessionDir, file: "labels.json")
      return
    }
    try writePrivateJSON(labels, in: sessionDir, file: "labels.json")
  }

  static func parseLabelAssignments(_ pairs: [String]) throws -> [(key: String, value: String)] {
    try pairs.map { pair in
      guard let eq = pair.firstIndex(of: "=") else {
        throw RostaError("Label must be in key=value format: '\(pair)'.")
      }
      let key = String(pair[..<eq])
      let value = String(pair[pair.index(after: eq)...])
      try validateLabelKey(key)
      try validateLabelValue(value)
      return (key, value)
    }
  }

  static func parseLabelsFlag(_ raw: String) throws -> [(key: String, value: String)] {
    try parseLabelAssignments(raw.split(whereSeparator: \.isWhitespace).map(String.init))
  }

  static func validateLabelKey(_ key: String) throws {
    guard !key.isEmpty, key.utf8.count <= maxLabelKeyBytes,
          key.wholeMatch(of: /[A-Za-z0-9._-]{1,64}/) != nil
    else { throw RostaError("Invalid label key '\(key)'.") }
  }

  static func validateLabelValue(_ value: String) throws {
    guard value.utf8.count <= maxLabelValueBytes,
          !value.unicodeScalars.contains(where: {
            [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
          })
    else { throw RostaError("Label value exceeds limit or contains control characters.") }
  }

  static func applyLabels(_ assignments: [(key: String, value: String)], to existing: [String: String]) throws
    -> [String: String]
  {
    var updated = existing
    for (key, value) in assignments {
      if value.isEmpty {
        updated.removeValue(forKey: key)
      } else {
        updated[key] = value
      }
    }
    guard updated.count <= maxLabelCount else {
      throw RostaError("A session may have at most \(maxLabelCount) labels.")
    }
    return updated
  }

  static func formatLabelsInline(_ labels: [String: String]) -> String {
    labels.keys.sorted().map { "\($0)=\(labels[$0] ?? "")" }.joined(separator: " ")
  }

  static func recordTrackedEnvironment(
    in sessionDir: String,
    sessionName: String,
    sessionsDirectory: String,
    cwd: String,
    callerEnvironment: [String: String]
  ) {
    var tracked: [String: String] = [
      "ROSTA_SESSION": sessionName,
      "TAMOK_KEEPER_DIRECTORY": sessionsDirectory,
      "PWD": cwd,
    ]
    let rawList = [callerEnvironment["ROSTA_TRACK_ENV"], callerEnvironment["ZMX_TRACK_ENV"]]
      .compactMap(\.self).joined(separator: ",")
    let names = rawList.split { $0 == "," || $0 == ":" || $0.isWhitespace }.map(String.init)
    for key in names where tracked.count < 64 {
      guard key.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,63}/) != nil,
            let val = callerEnvironment[key], val.utf8.count <= 4096
      else { continue }
      tracked[key] = val
    }
    try? writePrivateJSON(tracked, in: sessionDir, file: "env.json")
  }

  static func loadTrackedEnvironment(
    in sessionDir: String,
    sessionName: String,
    sessionsDirectory: String,
    liveCwd: String?
  ) -> [String: String] {
    var env = readPrivateJSON([String: String].self, in: sessionDir, file: "env.json") ?? [:]
    env["ROSTA_SESSION"] = sessionName
    env["TAMOK_KEEPER_DIRECTORY"] = sessionsDirectory
    if let liveCwd, !liveCwd.isEmpty {
      env["PWD"] = liveCwd
    }
    return env
  }

  static func shellSingleQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}
