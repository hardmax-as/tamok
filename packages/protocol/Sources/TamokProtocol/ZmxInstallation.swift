#if os(macOS) || os(Linux)
  import Foundation

  /// The Mac workspace and host must address the same compatible zmx daemon namespace.
  public struct ZmxInstallation: Equatable, Sendable {
    public enum ABI: Equatable, Sendable {
      case packed081, version1
    }

    public static let supportedVersions = "0.8.1 or 1.0.0–1.0.2"
    public let abi: ABI
    public static let bundled = "/Applications/supacode.app/Contents/Resources/zmx/zmx"
    public let executable: String
    public let directory: URL

    public static func candidates(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
      [home.appending(path: ".local/bin/zmx").path, "/opt/homebrew/bin/zmx", "/usr/local/bin/zmx", bundled]
    }

    public init?(executable: String, versionOutput: String) {
      let fields = versionOutput.split(separator: "\n").map { $0.split(separator: "\t") }
      let versions = fields.filter { $0.first == "zmx" }
      guard versions.count == 1, let version = versions.first, version.count == 2 else { return nil }
      switch version[1] {
      case "0.8.1": abi = .packed081
      case "1.0.0", "1.0.1", "1.0.2": abi = .version1
      default: return nil
      }
      let directories = fields.filter { $0.first == "socket_dir" }
      guard directories.count == 1, let field = directories.first, field.count == 2, field[1].hasPrefix("/") else {
        return nil
      }
      self.executable = executable
      directory = URL(fileURLWithPath: String(field[1]), isDirectory: true)
    }
  }
#endif
