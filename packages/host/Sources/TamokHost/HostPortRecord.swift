#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// The host as Tamok Workspace bundles it (TAM-129): `<Workspace>.app/Contents/Helpers/TamokHost.app/Contents/MacOS/
/// tamok-host`. Its login service keeps data under the Workspace's own folder, so commands run from the bundle use
/// that folder too, never the developer host's `~/Library/Application Support/Tamok`.
enum BundledHelper {
  /// Where an executable sits: outside any Workspace, as Workspace's helper, or at the helper's place in a bundle
  /// whose identifier cannot be read (a damaged or tampered copy).
  enum Placement: Equatable {
    case outside
    case bundled(String)
    case unidentified
  }

  /// A helper in a damaged bundle stops instead of falling back to the developer host's folder.
  struct Unidentified: Error, CustomStringConvertible {
    var description: String {
      "This tamok-host is inside an app bundle whose identifier cannot be read. Reinstall Tamok Workspace, or set "
        + "TAMOK_DATA_DIR to the host's data folder."
    }
  }

  static func placement(executable: URL) -> Placement {
    let macOS = executable.deletingLastPathComponent()
    let helperContents = macOS.deletingLastPathComponent()
    let helperApp = helperContents.deletingLastPathComponent()
    let helpers = helperApp.deletingLastPathComponent()
    let contents = helpers.deletingLastPathComponent()
    guard macOS.lastPathComponent == "MacOS", helperContents.lastPathComponent == "Contents",
          helperApp.lastPathComponent == "TamokHost.app", helpers.lastPathComponent == "Helpers",
          contents.lastPathComponent == "Contents", contents.deletingLastPathComponent().pathExtension == "app"
    else { return .outside }
    guard let data = try? Data(contentsOf: contents.appending(path: "Info.plist")), data.count <= 256 * 1024,
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let identifier = plist["CFBundleIdentifier"] as? String, isBundleIdentifier(identifier)
    else { return .unidentified }
    return .bundled(identifier)
  }

  /// The Workspace's bundle identifier when `executable` is its helper, else nil.
  static func workspaceIdentifier(executable: URL) -> String? {
    if case let .bundled(identifier) = placement(executable: executable) {
      return identifier
    }
    return nil
  }

  /// The data folder the bundled login service uses, `~/Library/Application Support/<Workspace id>/Host`, or nil
  /// outside a Workspace. Throws for a helper in a bundle whose identifier cannot be read.
  static func dataDirectory(executable: URL?, support: URL) throws -> URL? {
    guard let executable else { return nil }
    switch placement(executable: executable.resolvingSymlinksInPath()) {
    case .outside: return nil
    case let .bundled(identifier):
      return support.appending(path: identifier, directoryHint: .isDirectory).appending(path: "Host")
    case .unidentified: throw Unidentified()
    }
  }

  private static func isBundleIdentifier(_ text: String) -> Bool {
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-".utf8)
    return (3 ... 155).contains(text.utf8.count) && text.utf8.allSatisfy(allowed.contains) && text.contains(".")
      && !text.hasPrefix(".") && !text.hasSuffix(".") && !text.contains("..")
  }
}

/// The loopback port a running host listens on, kept in its data folder as `<pid> <port>` (TAM-129). The bundled
/// login service starts with `--port 0`, so `tamok-host pair` reads the port here to show the right Serve route,
/// and the next start asks for the same port first, so a Serve route made for it keeps working after a restart.
enum HostPortRecord {
  static let fileName = "listening-port"

  static func write(port: Int, pid: Int32 = getpid(), directory: URL) throws {
    try SecureFile.write(Data("\(pid) \(port)\n".utf8), to: directory.appending(path: fileName))
  }

  static func read(directory: URL) -> (pid: Int32, port: Int)? {
    guard let data = try? Data(contentsOf: directory.appending(path: fileName)), data.count <= 64,
          let text = String(data: data, encoding: .utf8) else { return nil }
    let parts = text.split(whereSeparator: \.isWhitespace)
    guard parts.count == 2, let pid = Int32(parts[0]), pid > 0, let port = Int(parts[1]), (1 ... 65535).contains(port)
    else { return nil }
    return (pid, port)
  }

  /// The port of the host that wrote the record, while that process still runs.
  static func live(directory: URL, isRunning: (Int32) -> Bool = processExists) -> Int? {
    guard let record = read(directory: directory), isRunning(record.pid) else { return nil }
    return record.port
  }

  /// For `serve --port 0`: the last recorded port while nothing listens on it, else nil (a free port is picked).
  static func reusable(directory: URL, isFree: (Int) -> Bool = loopbackPortIsFree) -> Int? {
    guard let record = read(directory: directory), isFree(record.port) else { return nil }
    return record.port
  }

  static func processExists(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
  }

  /// Binds 127.0.0.1:`port` the way the server does (address reuse on) and lets it go again.
  static func loopbackPortIsFree(_ port: Int) -> Bool {
    let descriptor = socket(AF_INET, PlatformSocket.stream, 0)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var one: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    #if canImport(Darwin)
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port).bigEndian)
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
      }
    }
  }
}

extension TamokCommandLine {
  /// The bundled login service asks for any free port (0). Ask for the last one first, so a Serve route made for it
  /// keeps working after a restart (TAM-129). Fixture hosts always take a fresh port.
  static func servePort(_ requested: Int, fixtures: Bool, directory: URL) -> Int {
    guard requested == 0, !fixtures else { return requested }
    return HostPortRecord.reusable(directory: directory) ?? 0
  }
}
