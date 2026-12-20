import Darwin
import Foundation

nonisolated struct BundledHostInstallation: Sendable {
  let app: URL
  let home: URL
  let identifier: String

  var label: String {
    identifier + ".host-agent"
  }

  var helper: URL {
    app.appending(path: "Contents/Helpers/TamokHost.app/Contents/MacOS/tamok-host")
  }

  /// The login service's data folder, as its launch manifest sets `TAMOK_DATA_DIR`.
  var dataDirectory: URL {
    home.appending(path: "Library/Application Support/\(identifier)/Host")
  }

  static let current: Self? = {
    guard !CommandLine.arguments.contains("--fixtures"),
          ProcessInfo.processInfo.environment["TAMOK_DISPOSABLE_WORKSPACE"] == nil,
          let identifier = Bundle.main.bundleIdentifier else { return nil }
    let installation = Self(
      app: Bundle.main.bundleURL, home: FileManager.default.homeDirectoryForCurrentUser, identifier: identifier
    )
    let manifest = installation.app.appending(path: "Contents/Library/LaunchAgents/\(installation.label).plist")
    return FileManager.default.fileExists(atPath: manifest.path) ? installation : nil
  }()

  var installedInApplications: Bool {
    let parent = app.resolvingSymlinksInPath().deletingLastPathComponent().path
    return ["/Applications", home.appending(path: "Applications").resolvingSymlinksInPath().path].contains(parent)
  }

  var fileConflict: String? {
    guard installedInApplications else {
      return "Move Workspace to Applications or your personal Applications folder, then reopen it there."
    }
    let legacyPaths = [
      "Library/LaunchAgents/com.hardmax.tamok-host.plist", ".local/bin/tamok-host", "Library/Application Support/Tamok",
    ]
    if legacyPaths.contains(where: { FileManager.default.fileExists(atPath: home.appending(path: $0).path) }) {
      return "An existing Tamok host installation or data folder was found. Migrate it before enabling this host."
    }
    let support = home.appending(path: "Library/Application Support").resolvingSymlinksInPath()
    let parent = support.appending(path: identifier)
    if [parent, parent.appending(path: "Host")].contains(where: {
      (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) != nil
    }) {
      return "The host data folder points to another location. Check its location before enabling the service."
    }
    guard FileManager.default.isExecutableFile(atPath: helper.path) else {
      return "The bundled host is missing. Install a complete copy of Workspace."
    }
    return nil
  }

  @concurrent func enableConflict() async -> String? {
    if let fileConflict {
      return fileConflict
    }
    if job("com.hardmax.tamok-host") != nil || job(label) != nil {
      return "A host job is already loaded. Resolve the existing installation before enabling this host."
    }
    if LocalCommand.read("/usr/sbin/lsof", ["-nP", "-iTCP:47800", "-sTCP:LISTEN", "-Fn"]) != nil {
      return "Another listener may be using the developer host port (47800). Check the existing host before enabling."
    }
    return nil
  }

  private func job(_ name: String) -> Data? {
    LocalCommand.read("/bin/launchctl", ["print", "gui/\(getuid())/\(name)"])
  }

  @concurrent func healthyPort() async -> Int? {
    healthyPort(jobInfo: job(label))
  }

  func healthyPort(jobInfo: Data?) -> Int? {
    guard let jobInfo, let pid = Self.jobPID(jobInfo) else { return nil }
    var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
          String(bytes: path.prefix { $0 != 0 }, encoding: .utf8) == helper.resolvingSymlinksInPath().path,
          let sockets = LocalCommand.read("/usr/sbin/lsof", [
            "-nP", "-a", "-p", String(pid), "-iTCP", "-sTCP:LISTEN", "-Fn",
          ]),
          let port = Self.loopbackPort(sockets), LocalHostHealth.reachable(port: port) else { return nil }
    return port
  }

  static func jobPID(_ data: Data) -> Int32? {
    guard let text = String(bytes: data, encoding: .utf8) else { return nil }
    let lines = text.split(separator: "\n")
    guard let line = lines.first(where: { $0.hasPrefix("\tpid = ") }),
          let pid = Int32(line.dropFirst("\tpid = ".count)), pid > 0 else { return nil }
    return pid
  }

  static func loopbackPort(_ data: Data) -> Int? {
    guard let text = String(bytes: data, encoding: .utf8) else { return nil }
    let names = text.split(separator: "\n").filter { $0.hasPrefix("n") }
    let prefix = "n127.0.0.1:"
    guard names.count == 1, let line = names.first, line.hasPrefix(prefix),
          let port = UInt16(line.dropFirst(prefix.count)), port > 0 else { return nil }
    return Int(port)
  }
}
